# SPDX-License-Identifier: MIT
"""rungic-android-host, Android's screen for a computer (docs/124 §7), offline: its keys, typing,
scrcpy messages, the viewer's control stream and the scrcpy handshake against a fake scrcpy session.
Rungic Link's gateway talking to its control socket is tested with the gateway (kevinzhow/rungic-link,
gateway/tests/test_rungic_link_android.py)."""
import importlib.machinery
import importlib.util
import json
import os
import secrets
import socket
import struct
import sys
import threading
import time
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'gateway/platform'))     # rungic_services, which the host imports in gateway mode


def load_host():
    loader = importlib.machinery.SourceFileLoader('rungic_android_host_input',
                                                  str(ROOT / 'gateway/platform/rungic-android-host'))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


host = load_host()


class Session:
    """A scrcpy session as the host drives it: records the calls."""

    def __init__(self):
        self.calls, self.meta = [], 0

    def key(self, action, keycode, repeat=0):
        self.calls.append(('key', action, keycode, repeat))

    def text(self, value):
        self.calls.append(('text', value))

    def set_clipboard(self, value, paste=False, sequence=0):
        if len(value.encode()) > host.CLIPBOARD_MAX:
            raise ValueError('clipboard text too large')
        self.calls.append(('clipboard', value, paste))

    def rotate(self):
        self.calls.append(('rotate',))


def android_host(session=None):
    """An AndroidHost without its RDP server: what the key, text and control paths use."""
    h = object.__new__(host.AndroidHost)
    h.session, h.buttons, h.held, h.touches = session, 0, {}, {}
    h.typing = host.Typing(h.type_text, settle=0.01)
    h.watchers, h.watch_lock = set(), threading.Lock()
    h.inputs = host.InputCounts()
    return h


# ---- rungic-android-host ---------------------------------------------------------------------------
# covers: desktop.rungic-link-android/E4
def test_the_toolbar_keys_are_pc_multimedia_scancodes_for_the_android_keys_of_the_same_name():
    ext = {code: key for (extended, code), key in host.KEYS.items() if extended}
    assert {ext[0x6A], ext[0x32], ext[0x5D], ext[0x30], ext[0x2E], ext[0x20], ext[0x5E]} == {4, 3, 82, 24, 25, 164, 26}
    assert (ext[0x6A], ext[0x32], ext[0x5D], ext[0x5E]) == (4, 3, 82, 26)          # Back, Home, Menu, Power
    assert (ext[0x30], ext[0x2E], ext[0x20]) == (24, 25, 164)                        # Volume up, down, mute
    assert host.KEYS[(0, 0x3D)] == 187, 'F3 stays recent apps'


# covers: desktop.rungic-link-android/E5
def test_a_mac_keyboard_has_every_key_mapped():
    """docs/124 §7.2: what a Mac keyboard (and a full one with a keypad) sends, by RDP scancode."""
    keys = host.KEYS
    punctuation = {0x0C: 69, 0x0D: 70, 0x1A: 71, 0x1B: 72, 0x2B: 73, 0x27: 74, 0x28: 75, 0x29: 68,
                   0x33: 55, 0x34: 56, 0x35: 76}
    assert all(keys[(0, c)] == k for c, k in punctuation.items())
    assert keys[(1, 0x53)] == 112, 'Fn+Delete is forward delete'
    assert [keys[(0, c)] for c in (0x3E, 0x3F, 0x40, 0x41, 0x42, 0x43, 0x44, 0x57, 0x58)] == list(range(134, 143))
    assert keys[(0, 0x3A)] == 115 and keys[(1, 0x52)] == 124                         # Caps Lock, Insert
    keypad = [keys[(0, c)] for c in (0x52, 0x4F, 0x50, 0x51, 0x4B, 0x4C, 0x4D, 0x47, 0x48, 0x49)]
    assert keypad == list(range(144, 154))
    assert (keys[(1, 0x35)], keys[(0, 0x37)], keys[(0, 0x4A)], keys[(0, 0x4E)], keys[(0, 0x53)]) == (154, 155, 156, 157, 158)
    assert keys[(1, 0x48)] == 19 and keys[(1, 0x4B)] == 21                           # arrows still extended
    assert keys[(1, 0x47)] == 122 and keys[(0, 0x47)] == 151, 'Home and keypad 7 differ by the extended flag'


# covers: desktop.rungic-link-android/E5
def test_a_held_key_repeats_with_a_count_and_starts_again_after_release():
    session = Session()
    h = android_host(session)
    for flags in (0, 0, 0, host.KBD_RELEASE, 0):
        h.keyboard(flags | host.KBD_EXTENDED, 0x6A)                                # held Back, released, again
    assert session.calls == [('key', 0, 4, 0), ('key', 0, 4, 1), ('key', 0, 4, 2), ('key', 1, 4, 0), ('key', 0, 4, 0)]


def type_units(h, text):
    for unit in struct.unpack(f'<{len(text.encode("utf-16-le")) // 2}H', text.encode('utf-16-le')):
        h.handle(host.Event(0, 4, 0, unit, 0, 0))


def wait_for(predicate, timeout=2.0):
    deadline = time.monotonic() + timeout
    while not predicate():
        assert time.monotonic() < deadline
        time.sleep(0.01)


# covers: desktop.rungic-link-android/E5
def test_typed_ascii_is_scrcpy_text_and_anything_else_is_pasted_through_the_clipboard():
    session = Session()
    h = android_host(session)
    h.generation = 0
    type_units(h, 'hi there')
    wait_for(lambda: session.calls)
    assert session.calls == [('text', 'hi there')], 'one burst, one message'
    session.calls.clear()
    type_units(h, '你好👍')                         # an IME commit and an emoji (a surrogate pair)
    wait_for(lambda: session.calls)
    assert session.calls == [('clipboard', '你好👍', True)]
    session.calls.clear()
    h.type_text('x' * 700)
    assert [c[1] for c in session.calls] == ['x' * 300, 'x' * 300, 'x' * 100]


# covers: desktop.rungic-link-android/E6
def test_scrcpy_messages_on_the_wire():
    a, b = socket.socketpair()
    s = object.__new__(host.Scrcpy)
    s.control, s.video, s.lock, s.meta = a, None, threading.Lock(), 0
    s.set_clipboard('é', paste=True)
    s.rotate()
    s.key(0, 4, 3)
    got = b.recv(100)
    assert got == (struct.pack('>BqBI', 9, 0, 1, 2) + 'é'.encode() + b'\x0b'
                   + struct.pack('>BBiii', 0, 0, 4, 3, 0))
    with pytest.raises(ValueError):
        s.set_clipboard('x' * (host.CLIPBOARD_MAX + 1))
    # Device messages: an acknowledgement, a UHID output and two clipboards, then the end.
    seen = []
    b.sendall(struct.pack('>Bq', 1, 7) + struct.pack('>BHH', 2, 1, 3) + b'abc'
              + struct.pack('>BI', 0, 6) + '复制'.encode() + struct.pack('>BI', 0, 2) + b'ok')
    b.shutdown(socket.SHUT_WR)
    s.device_messages(seen.append)
    assert seen == ['复制', 'ok']
    a.close()
    b.close()


class Rsh:
    """The RDP server's C ABI as the host calls it outside its loop: records disconnects."""

    def __init__(self):
        self.disconnected = []

    def rsh_server_disconnect(self, server, generation):
        self.disconnected.append(generation)


def wired_session():
    """A Scrcpy session on a socket pair, as AndroidHost drives it; -> (session, scrcpy's end)."""
    a, b = socket.socketpair()
    s = object.__new__(host.Scrcpy)
    s.control, s.video, s.lock, s.meta, s.width, s.height = a, socket.socket(socket.AF_UNIX), threading.Lock(), 0, 864, 1920
    return s, b


# covers: desktop.rungic-link-android/E8
def test_a_control_stream_that_fails_disconnects_the_viewer_instead_of_freezing_it():
    """G100 2026-12-22: a picture that stays while input goes nowhere looks like a hung app. Input
    that cannot be written to scrcpy (gone, or a 15 s send timeout that may have written half a
    message) ends that viewer: the computer says the remote desktop closed and can open it again."""
    s, b = wired_session()
    h = android_host(s)
    h.rsh, h.server, h.generation = Rsh(), None, 7
    h.handle(host.Event(7, 5, host.PTR_BUTTON1 | host.PTR_DOWN, 0, 10, 20))
    assert len(b.recv(100)) == 32 and (s.sent, s.failed) == (1, 0)
    b.close()                                          # scrcpy went away
    with pytest.raises(OSError):
        for _ in range(64):                            # the first writes may still be buffered
            h.handle(host.Event(7, 5, host.PTR_MOVE, 0, 11, 21))
    h.input_failed(OSError('broken'))
    assert h.rsh.disconnected == [7] and h.session is None and s.failed == 1
    # The loop goes on: the next event finds no session and is only counted.
    h.handle(host.Event(7, 5, host.PTR_MOVE, 0, 11, 21))
    assert h.inputs.take() == {'pointer': 2 + _, 'dropped': 1}


# covers: desktop.rungic-link-android/E8
def test_the_stats_line_shows_each_hop_even_when_nothing_moved():
    """Every 10 s while a viewer is connected: frames, acknowledgements, the RDP server's input count,
    the input this host handed on by kind and the control messages written to scrcpy, with zeros when
    a hop went quiet (G100 2026-12-22: no line at all after the picture stopped). No content."""
    snap = host.ServerStats()
    snap.connected, snap.queued_frames, snap.unacknowledged_frames = 1, 0, 2
    s, b = wired_session()
    s.sent, s.failed = 40, 0
    line = host.stats_line(10, [], [], [], snap, 0, {}, s)
    assert line == ('stats: 0 frames (0.0/s) ack p50 0.0 p95 0.0 ms; queue p50 0.0 p95 0.0 ms; send p50 0.0 ms; '
                    'queued 0 unacked 2; input rdp 0, host none, scrcpy sent 40 failed 0')
    counts = host.InputCounts()
    for kind in (5, 5, 3, 4, 6, 'dropped'):
        counts.count(kind)
    line = host.stats_line(10, [8.0, 12.0], [1.0], [2.0], snap, 6, counts.take(), s)
    assert line.startswith('stats: 1 frames (0.1/s) ack p50 12.0 p95 12.0 ms;')
    assert line.endswith('input rdp 6, host dropped 1 key 1 pointer 2 text 1 xpointer 1, scrcpy sent 40 failed 0')
    assert counts.take() == {}
    snap.connected = 0
    assert host.stats_line(10, [], [], [], snap, 0, {}, None) is None             # no viewer, nothing moved
    b.close()
    s.close()


# covers: desktop.rungic-link-android/E8
def test_scrcpy_ending_under_a_viewer_disconnects_it():
    """The picture's end (scrcpy exited) is the viewer's end too; a viewer that went first is not."""
    video, phone = socket.socketpair()
    s = object.__new__(host.Scrcpy)
    s.video, s.control, s.lock = video, None, threading.Lock()
    h = android_host(s)
    h.rsh, h.server, h.generation = Rsh(), None, 3
    phone.close()
    h.pump(s, 3)
    assert h.rsh.disconnected == [3]
    h.session = None                                  # the viewer had gone (stop): nothing more to end
    h.pump(s, 3)
    assert h.rsh.disconnected == [3]
    video.close()


# covers: desktop.rungic-link-android/E2
def test_the_android_host_opens_control_only_after_scrcpys_first_byte(monkeypatch):
    """docs/124: through a relay a connect succeeds before scrcpy accepts it, so the control socket is
    opened only once the video socket has read scrcpy's first byte; a relay with nobody behind it
    (closed at once) is retried."""
    import importlib.machinery
    import importlib.util
    loader = importlib.machinery.SourceFileLoader('rungic_android_host_handshake',
                                                  str(ROOT / 'gateway/platform/rungic-android-host'))
    host = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(host)
    name = f'rungic-test-scrcpy-{os.getpid()}-{time.monotonic_ns()}'
    monkeypatch.setattr(host, 'SOCKET', name)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind('\0' + name)
    server.listen(4)
    events = []

    def scrcpy():
        dead, _ = server.accept()   # a relay with nobody behind it yet
        dead.close()
        video, _ = server.accept()
        events.append('video')
        time.sleep(0.2)             # scrcpy writes its byte a while after the relayed connect
        events.append('byte')
        video.sendall(b'\0')
        control, _ = server.accept()
        events.append('control')
        video.sendall(b'h264' + struct.pack('>III', 0x80000000, 864, 1920))
        time.sleep(0.5)
        video.close()
        control.close()

    thread = threading.Thread(target=scrcpy, daemon=True)
    thread.start()
    try:
        session = host.Scrcpy(wait=3)
        assert (session.width, session.height) == (864, 1920)
        assert events == ['video', 'byte', 'control']
        session.video.close()
        session.control.close()
    finally:
        thread.join(2)
        server.close()


# The X70's own SPS and PPS (scrcpy 5.1, 872x1920, 2026-12-23 03:51Z): the config packet scrcpy sends first.
X70_CONFIG = bytes.fromhex('000000016764002aacb406e078f2f3506060506d0a1350' '0000000168ee06f2c0')


class Submitted:
    """The RDP server's C ABI as pump calls it: every frame submitted, with its size and key flag."""

    def __init__(self):
        self.frames, self.disconnected = [], []

    def rsh_server_snapshot(self, server, snap):
        pass                                           # nothing queued

    def rsh_server_submit(self, server, generation, data, size, width, height, key):
        self.frames.append((bytes(data[:size]), width, height, key))
        return 1

    def rsh_server_disconnect(self, server, generation):
        self.disconnected.append(generation)


def services_scrcpy(token, frames, width=872, height=1920):
    """The phone's 本机服务 behind an adb forward of its screen port: each connection proves the token
    (Token.admits) before scrcpy's bytes; the video one gets the first byte, the codec, the session
    and `frames` [(flags, data)]. -> (the listening socket, the thread, what it saw)."""
    import rungic_services
    server = socket.create_server(('127.0.0.1', 0))
    seen = {'admitted': 0}

    def run():
        conns = []
        try:
            for _ in range(2):
                conn, _ = server.accept()
                conn.settimeout(5)
                nc = host.exactly(conn, 32)
                ns = secrets.token_bytes(32)
                conn.sendall(ns + rungic_services.proof(token, b'service', host.SOCKET, nc, ns))
                if host.exactly(conn, 32) != rungic_services.proof(token, b'client', host.SOCKET, nc, ns):
                    conn.close()
                    return
                seen['admitted'] += 1
                conns.append(conn)
                if len(conns) == 1:
                    conn.sendall(b'\0')                      # send_dummy_byte, then the control socket
            video, control = conns
            video.sendall(b'h264' + struct.pack('>III', 0x80000000, width, height))
            for flags, data in frames:
                video.sendall(struct.pack('>QI', flags, len(data)) + data)
        except (EOFError, OSError):
            pass                                               # the client gave up (another token)
        finally:
            for conn in conns:
                conn.close()
            server.close()
    thread = threading.Thread(target=run, daemon=True)
    thread.start()
    return server, thread, seen


# covers: desktop.rungic-link-gateway-mode/E8
def test_in_gateway_mode_the_host_takes_the_picture_only_through_the_cable_and_the_token(tmp_path, monkeypatch):
    """docs/129 §6, as `rungic-gateway screen-host` runs it: its own RemoteSurface Host and login, and
    scrcpy reached on the port cable.json names (the adb forward to the phone's screen port) after the
    本机服务 proved the token; not at all while the phone is not plugged in here. Its frames go to the
    RDP server at the session's size, the config packet ahead of the keyframe."""
    token = b'Xq3v-0123456789abcdefghijklmnopqrstuvwxyzAB'
    (tmp_path / 'token').write_bytes(token)
    cable = tmp_path / 'cable.json'
    monkeypatch.setenv('RUNGIC_SERVICES_TOKEN_FILE', str(tmp_path / 'token'))
    monkeypatch.setenv('RUNGIC_SCREEN_CABLE', str(cable))
    monkeypatch.setenv('RUNGIC_REMOTE_HOST', str(tmp_path / 'rsh/current/bin/remote-surface-host'))
    monkeypatch.setenv('RUNGIC_ANDROID_HOST_CONFIG', str(tmp_path / 'screen/host.json'))
    monkeypatch.setenv('RUNGIC_SERVICES_LINK', str(tmp_path / 'no-phone-link.sock'))   # never the phone link
    cabled = load_host()
    assert cabled.HOST == tmp_path / 'rsh/current' and cabled.CONFIG == tmp_path / 'screen/host.json'
    for found in (None, {'adb': 'adb', 'serial': None, 'screen': None}, {'adb': 'adb', 'serial': 'PHONE0000A', 'screen': None},
                  {'adb': 'adb', 'serial': 'PHONE0000A', 'screen': {'port': 0}}):
        cable.unlink(missing_ok=True)
        if found:
            cable.write_text(json.dumps(found))
        with pytest.raises(OSError, match='not plugged in'):
            cabled.Scrcpy.connect()
    key, delta = b'\0\0\0\1\x65' + os.urandom(3000), b'\0\0\0\1\x41' + os.urandom(300)
    frames = [(1 << 62, X70_CONFIG), ((1 << 61) | 1000, key), (34000, delta), (68000, delta)]
    server, thread, seen = services_scrcpy(token, frames)
    cable.write_text(json.dumps({'adb': 'adb', 'serial': 'PHONE0000A', 'screen': {'port': server.getsockname()[1],
                                                                            'width': 1264, 'height': 2780}}))
    session = cabled.Scrcpy(wait=3)
    assert (session.width, session.height) == (872, 1920) and seen['admitted'] == 2
    h = android_host(session)
    h.rsh, h.server, h.generation = Submitted(), None, 4
    h.pump(session, 4)
    thread.join(5)
    assert h.rsh.frames == [(cabled.normalize_annexb_sps(X70_CONFIG) + key, 872, 1920, 1),
                            (delta, 872, 1920, 0), (delta, 872, 1920, 0)]
    assert h.rsh.disconnected == [4]                    # the picture ended: so does the viewer
    session.close()
    # another token behind the port: nothing usable is sent, scrcpy is never reached
    server, thread, seen = services_scrcpy(b'another-token-0123456789abcdefghijklmnopqrs', frames)
    cable.write_text(json.dumps({'adb': 'adb', 'serial': 'PHONE0000A', 'screen': {'port': server.getsockname()[1]}}))
    with pytest.raises(PermissionError):
        cabled.Scrcpy.connect()
    thread.join(5)
    assert seen['admitted'] == 0


def unpack_touch_packets(sock, count, expect_eof=False):
    data = host.exactly(sock, count * 32)
    if expect_eof:
        assert sock.recv(1) == b''
    else:
        assert_no_packet(sock)
    return [struct.unpack_from('>BBqiiHHHii', data, i * 32) for i in range(count)]


def assert_no_packet(sock):
    sock.setblocking(False)
    try:
        with pytest.raises(BlockingIOError):
            sock.recv(1)
    finally:
        sock.setblocking(True)


# covers: desktop.rungic-link-android/rdpei-multitouch
def test_rdpei_enable_touch_called_before_server_start_and_falls_back_when_missing(tmp_path, monkeypatch):
    cfg = tmp_path / 'host.json'
    cfg.write_text(json.dumps({'username': 'u', 'password': 'p', 'certificate': 'c', 'privateKey': 'k'}))
    monkeypatch.setattr(host, 'CONFIG', cfg)
    monkeypatch.setattr(host, 'ControlServer', lambda _h: None)
    monkeypatch.setattr(host.threading, 'Thread', lambda *a, **kw: type('T', (), {'start': lambda self: None})())

    def make_fake_rsh(*, with_touch=True, touch_ok=1, handle=0x1234):
        class FakeRsh:
            def __init__(self):
                self.calls = []

            def rsh_server_create(self, *args):
                self.calls.append(('create', args[1]))
                return handle

            def rsh_server_enable_session_channel(self, server, payload):
                self.calls.append(('enable_session_channel', server, payload))
                return 1

            def rsh_server_start(self, server):
                self.calls.append(('start', server))
                return 1

            def rsh_server_error(self, server, buf, size):
                buf.value = b'err'

        fake = FakeRsh()
        if with_touch:
            def rsh_server_enable_touch(server, max_contacts):
                fake.calls.append(('enable_touch', server, max_contacts))
                return touch_ok
            fake.rsh_server_enable_touch = rsh_server_enable_touch
        return fake

    rsh = make_fake_rsh(with_touch=True, touch_ok=1)
    monkeypatch.setattr(host, 'load_server', lambda: rsh)
    h = host.AndroidHost(3391)
    assert rsh.calls == [
        ('create', 3391),
        ('enable_session_channel', 0x1234, b'{}'),
        ('enable_touch', 0x1234, 10),
        ('start', 0x1234),
    ]
    assert h.touches == {}

    rsh_fail = make_fake_rsh(with_touch=True, touch_ok=0)
    monkeypatch.setattr(host, 'load_server', lambda: rsh_fail)
    host.AndroidHost(3391)
    assert [c[0] for c in rsh_fail.calls] == ['create', 'enable_session_channel', 'enable_touch', 'start']

    rsh_old = make_fake_rsh(with_touch=False, handle=0x5678)
    monkeypatch.setattr(host, 'load_server', lambda: rsh_old)
    h_old = host.AndroidHost(3391)
    assert [c[0] for c in rsh_old.calls] == ['create', 'enable_session_channel', 'start']
    assert h_old.touches == {}


# covers: desktop.rungic-link-android/rdpei-multitouch
def test_load_server_binds_optional_enable_touch_and_tolerates_missing_symbol(tmp_path, monkeypatch):
    fake_host = tmp_path / 'host'
    (fake_host / 'bin').mkdir(parents=True)
    (fake_host / 'lib').mkdir(parents=True)
    src = fake_host / 'bin/remote-surface-host'
    src.write_bytes(b'stub')
    runtime = tmp_path / 'runtime'
    copy = runtime / 'rungic-android-host/bin/host.so'
    copy.parent.mkdir(parents=True)
    copy.write_bytes(b'stub')
    os.utime(src, (1000, 1000))
    os.utime(copy, (2000, 2000))
    monkeypatch.setattr(host, 'HOST', fake_host)
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(runtime))

    required = (
        'rsh_server_create', 'rsh_server_start', 'rsh_server_enable_session_channel',
        'rsh_server_poll_event', 'rsh_server_submit', 'rsh_server_disconnect',
        'rsh_server_snapshot', 'rsh_server_take_ack_samples', 'rsh_server_take_frame_samples',
        'rsh_server_error', 'rsh_server_destroy',
    )

    class FakeFn:
        restype = None
        argtypes = None

    def make_lib(with_touch):
        lib = type('FakeCDLL', (), {})()
        for name in required:
            setattr(lib, name, FakeFn())
        if with_touch:
            setattr(lib, 'rsh_server_enable_touch', FakeFn())
        return lib

    lib_with = make_lib(True)
    monkeypatch.setattr(host.C, 'CDLL', lambda _path: lib_with)
    loaded = host.load_server()
    assert loaded is lib_with
    assert loaded.rsh_server_enable_touch.restype is host.C.c_int
    assert loaded.rsh_server_enable_touch.argtypes == [host.C.c_void_p, host.C.c_uint16]

    lib_without = make_lib(False)
    monkeypatch.setattr(host.C, 'CDLL', lambda _path: lib_without)
    assert host.load_server() is lib_without


# covers: desktop.rungic-link-android/rdpei-multitouch
def test_rdpei_1_2_and_10_finger_multitouch_wire_packets_and_11th_ignored():
    assert host.RSH_EVENT_TOUCH == 11
    assert host.RSH_TOUCH_DOWN == 0x0001
    assert host.RSH_TOUCH_UPDATE == 0x0002
    assert host.RSH_TOUCH_UP == 0x0004
    assert host.RSH_TOUCH_CANCEL == 0x0020
    assert host.RSH_TOUCH_MAX_CONTACTS == 10

    s, b = wired_session()
    h = android_host(s)
    h.generation = 5
    try:
        h.handle(host.Event(5, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 0, 100, 200))
        h.handle(host.Event(5, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UPDATE, 0, 150, 250))
        h.handle(host.Event(5, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UP, 0, 150, 250))
        assert unpack_touch_packets(b, 3) == [
            (2, 0, 0, 100, 200, 864, 1920, 0xffff, 0, 0),
            (2, 2, 0, 150, 250, 864, 1920, 0xffff, 0, 0),
            (2, 1, 0, 150, 250, 864, 1920, 0, 0, 0),
        ]

        h.handle(host.Event(5, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 0, 200, 400))
        h.handle(host.Event(5, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 1, 600, 400))
        h.handle(host.Event(5, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UPDATE, 0, 120, 400))
        h.handle(host.Event(5, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UPDATE, 1, 680, 400))
        h.handle(host.Event(5, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UP, 0, 120, 400))
        h.handle(host.Event(5, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UP, 1, 680, 400))
        assert unpack_touch_packets(b, 6) == [
            (2, 0, 0, 200, 400, 864, 1920, 0xffff, 0, 0),
            (2, 0, 1, 600, 400, 864, 1920, 0xffff, 0, 0),
            (2, 2, 0, 120, 400, 864, 1920, 0xffff, 0, 0),
            (2, 2, 1, 680, 400, 864, 1920, 0xffff, 0, 0),
            (2, 1, 0, 120, 400, 864, 1920, 0, 0, 0),
            (2, 1, 1, 680, 400, 864, 1920, 0, 0, 0),
        ]

        for cid in range(10):
            h.handle(host.Event(5, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, cid, 50 + cid * 20, 300 + cid * 10))
        h.handle(host.Event(5, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 10, 400, 500))
        assert len(h.touches) == 10 and 10 not in h.touches
        assert unpack_touch_packets(b, 10) == [
            (2, 0, cid, 50 + cid * 20, 300 + cid * 10, 864, 1920, 0xffff, 0, 0) for cid in range(10)
        ]

        for cid in range(10):
            h.handle(host.Event(5, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UPDATE, cid, 60 + cid * 20, 310 + cid * 10))
        assert unpack_touch_packets(b, 10) == [
            (2, 2, cid, 60 + cid * 20, 310 + cid * 10, 864, 1920, 0xffff, 0, 0) for cid in range(10)
        ]

        for cid in range(10):
            h.handle(host.Event(5, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UP, cid, 60 + cid * 20, 310 + cid * 10))
        assert unpack_touch_packets(b, 10) == [
            (2, 1, cid, 60 + cid * 20, 310 + cid * 10, 864, 1920, 0, 0, 0) for cid in range(10)
        ]
        assert h.touches == {}

        h.handle(host.Event(5, 5, host.PTR_BUTTON1 | host.PTR_DOWN, 0, 40, 80))
        h.handle(host.Event(5, 5, host.PTR_BUTTON1, 0, 40, 80))
        assert unpack_touch_packets(b, 2) == [
            (2, 0, -2, 40, 80, 864, 1920, 0xffff, 0, 0),
            (2, 1, -2, 40, 80, 864, 1920, 0, 0, 0),
        ]

        h.handle(host.Event(99, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 0, 10, 10))
        assert_no_packet(b)
        assert h.inputs.take() == {'touch': 40, 'pointer': 2, 'dropped': 1}
    finally:
        b.close()
        s.close()


# covers: desktop.rungic-link-android/rdpei-multitouch
def test_rdpei_cancel_precedence_and_state_guards():
    s, b = wired_session()
    h = android_host(s)
    h.generation = 2
    try:
        h.handle(host.Event(2, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UPDATE, 3, 10, 20))
        h.handle(host.Event(2, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UP, 3, 10, 20))
        h.handle(host.Event(2, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_CANCEL, 3, 10, 20))
        h.handle(host.Event(2, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, -1, 10, 20))
        h.handle(host.Event(2, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 256, 10, 20))
        assert_no_packet(b)

        h.handle(host.Event(2, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 3, 100, 200))
        h.handle(host.Event(2, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 3, 300, 400))
        assert unpack_touch_packets(b, 1) == [(2, 0, 3, 100, 200, 864, 1920, 0xffff, 0, 0)]
        assert h.touches == {3: (100, 200)}

        h.handle(host.Event(2, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UP | host.RSH_TOUCH_CANCEL, 3, 110, 210))
        assert unpack_touch_packets(b, 1) == [(2, 3, 3, 110, 210, 864, 1920, 0, 0, 0)]
        assert h.touches == {}
    finally:
        b.close()
        s.close()


# covers: desktop.rungic-link-android/rdpei-multitouch
def test_rdpei_coordinate_clamping_across_orientation_change_and_zero_size():
    s, b = wired_session()
    video, phone = socket.socketpair()
    s.video.close()
    s.video = video
    h = android_host(s)
    h.rsh, h.server, h.generation = Submitted(), None, 6
    try:
        assert s.size == (864, 1920)
        h.handle(host.Event(6, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 0, -50, 5000))
        h.handle(host.Event(6, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UPDATE, 0, 999, -10))
        assert unpack_touch_packets(b, 2) == [
            (2, 0, 0, 0, 1919, 864, 1920, 0xffff, 0, 0),
            (2, 2, 0, 863, 0, 864, 1920, 0xffff, 0, 0),
        ]

        phone.sendall(struct.pack('>III', 0x80000000, 1920, 864))
        phone.close()
        h.pump(s, 99)
        assert s.size == (1920, 864) and (s.width, s.height) == (1920, 864)

        h.handle(host.Event(6, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UPDATE, 0, 2500, 1000))
        h.handle(host.Event(6, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UP, 0, -5, 900))
        assert unpack_touch_packets(b, 2) == [
            (2, 2, 0, 1919, 863, 1920, 864, 0xffff, 0, 0),
            (2, 1, 0, 0, 863, 1920, 864, 0, 0, 0),
        ]

        s.touch(host.TOUCH_ACTION_MOVE, 100, 200, pointer_id=1, size=(1000, 500))
        assert unpack_touch_packets(b, 1) == [(2, 2, 1, 100, 200, 1000, 500, 0xffff, 0, 0)]

        class RotatingScrcpy(host.Scrcpy):
            @property
            def size(self):
                current = super().size
                self._size = (864, 1920)
                return current

        rs = object.__new__(RotatingScrcpy)
        rs.control, rs.video, rs.lock, rs.meta, rs._size = s.control, None, threading.Lock(), 0, (1920, 864)
        rh = android_host(rs)
        rh.generation = 6
        rh.handle(host.Event(6, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 1, 2500, 1000))
        assert rs.size == (864, 1920)
        assert unpack_touch_packets(b, 1) == [(2, 0, 1, 1919, 863, 1920, 864, 0xffff, 0, 0)]

        h.handle(host.Event(6, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 2, 120, 340))
        assert unpack_touch_packets(b, 1) == [(2, 0, 2, 120, 340, 1920, 864, 0xffff, 0, 0)]
        s.size = (0, 0)
        h.handle(host.Event(6, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 3, 50, 60))
        h.handle(host.Event(6, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_UPDATE, 2, 90, 90))
        assert_no_packet(b)
        h.handle(host.Event(6, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_CANCEL, 2, 999, 999))
        assert unpack_touch_packets(b, 1) == [(2, 3, 2, 120, 340, 0, 0, 0, 0, 0)]
        assert h.touches == {}
    finally:
        b.close()
        s.close()


# covers: desktop.rungic-link-android/rdpei-multitouch
def test_rdpei_disconnect_cancels_held_contacts_and_handles_dead_socket():
    s, b = wired_session()
    h = android_host(s)
    h.generation = 8
    try:
        h.handle(host.Event(8, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 4, 400, 800))
        h.handle(host.Event(8, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 1, 100, 200))
        h.handle(host.Event(8, host.RSH_EVENT_TOUCH, host.RSH_TOUCH_DOWN, 9, 700, 1200))
        assert len(unpack_touch_packets(b, 3)) == 3

        h.handle(host.Event(8, 2, 0, 0, 0, 0))
        assert unpack_touch_packets(b, 3, expect_eof=True) == [
            (2, 3, 1, 100, 200, 864, 1920, 0, 0, 0),
            (2, 3, 4, 400, 800, 864, 1920, 0, 0, 0),
            (2, 3, 9, 700, 1200, 864, 1920, 0, 0, 0),
        ]
        assert h.session is None and h.touches == {}
    finally:
        b.close()
        s.close()

    class FailingSession:
        def __init__(self):
            self.attempted = []
            self.closed = False

        def touch(self, action, x, y, pressure=0xffff, pointer_id=-2):
            self.attempted.append((action, x, y, pressure, pointer_id))
            raise OSError('broken pipe')

        def close(self):
            self.closed = True

    fs = FailingSession()
    h2 = android_host(fs)
    h2.touches = {5: (50, 60), 2: (20, 30)}
    h2.stop()
    assert fs.attempted == [(3, 20, 30, 0, 2)]
    assert fs.closed is True and h2.session is None and h2.touches == {}

    h3 = android_host(None)
    h3.touches = {0: (10, 20)}
    h3.stop()
    assert h3.touches == {}


def test_adaptive_frame_pacer_bounds_congestion_and_recovers():
    pacer = host.AdaptiveFramePacer(window_s=10, alpha=0.5)
    assert pacer.inflight_budget() == host.INFLIGHT_BUDGET_BASE

    # Low-RTT uncongested LAN (7 ms): full base budget, no shedding at normal in-flight depth.
    pacer.observe_acks([7.0, 7.5, 7.2], now=1.0)
    assert pacer.inflight_budget() == host.INFLIGHT_BUDGET_BASE
    assert not pacer.should_shed(queued_frames=0, unacknowledged_frames=2, now=2.0, last_reset_at=0.0)

    # Standing queueing delay persists past the drain window (7 ms base -> 130 ms standing min):
    # budget tightens down to INFLIGHT_BUDGET_MIN, and sheds only after sustained excess.
    pacer.observe_acks([120.0, 125.0, 130.0, 130.0], now=2.0)
    assert pacer.inflight_budget() == host.INFLIGHT_BUDGET_MIN
    assert not pacer.should_shed(queued_frames=0, unacknowledged_frames=6, now=2.0, last_reset_at=0.0)
    assert pacer.should_shed(queued_frames=0, unacknowledged_frames=6, now=3.0, last_reset_at=0.0)
    # Within MIN_RESET_INTERVAL_S, adaptive shed waits instead of stalling for a keyframe it cannot request yet.
    assert not pacer.should_shed(queued_frames=0, unacknowledged_frames=6, now=4.5, last_reset_at=3.0)
    # Hard queue cap sheds immediately on P-frames (never keyframes), while moderate queue waits for sustained_s.
    assert pacer.should_shed(queued_frames=host.HARD_QUEUED_FRAMES, unacknowledged_frames=0, now=4.5, last_reset_at=3.0)
    # Recovery IDR keyframes always pass through (never shed the recovery point).
    assert not pacer.should_shed(queued_frames=0, unacknowledged_frames=12, now=5.5, last_reset_at=3.0, is_key=True)
    assert not pacer.should_shed(queued_frames=host.HARD_QUEUED_FRAMES, unacknowledged_frames=12, now=5.5, last_reset_at=3.0, is_key=True)

    # Congestion clears: recent minimum drains back to base RTT and budget opens back up.
    for i in range(8):
        pacer.observe_acks([7.0], now=6.0 + i * 0.1)
    assert pacer.inflight_budget() == host.INFLIGHT_BUDGET_BASE

    # Clean high-BDP WAN path (100 ms base RTT at 90 fps) scales budget with live frame cadence,
    # tightens under standing delay, and recovers once delay drains.
    wan = host.AdaptiveFramePacer(window_s=10, alpha=0.5)
    for i in range(10):
        wan.observe_frame(1.0 + i * (1.0 / 90.0))
    wan.observe_acks([100.0, 102.0, 99.0], now=1.2)
    clean_budget = wan.inflight_budget()
    assert clean_budget >= 13
    assert not wan.should_shed(queued_frames=0, unacknowledged_frames=10, now=2.0, last_reset_at=0.0)
    # Standing delay (+200 ms past drain window) tightens budget below clean_budget.
    wan.observe_acks([300.0, 305.0, 310.0], now=2.5)
    tight_budget = wan.inflight_budget()
    assert tight_budget < clean_budget
    # Draining back to base RTT re-opens the budget.
    for i in range(8):
        wan.observe_acks([100.0], now=3.5 + i * 0.1)
    assert wan.inflight_budget() >= clean_budget
    # Stale ACK samples past window_s are pruned on should_shed even when no new ACKs arrive.
    assert not wan.should_shed(queued_frames=0, unacknowledged_frames=10, now=20.0, last_reset_at=0.0)
    assert wan.min_ack_ms is None and wan.recent_min_ack_ms is None and wan.p95_ack_ms is None

    # Partial expiration inside window_s recomputes min_ack_ms so expired low RTTs do not create phantom delay.
    partial = host.AdaptiveFramePacer(window_s=10, alpha=0.5)
    partial.observe_acks([8.0], now=1.0)
    partial.observe_acks([150.0], now=5.0)
    assert not partial.should_shed(queued_frames=0, unacknowledged_frames=6, now=12.0, last_reset_at=0.0)
    assert partial.min_ack_ms == 150.0
    assert partial.recent_min_ack_ms == 150.0
    assert not partial.should_shed(queued_frames=0, unacknowledged_frames=6, now=13.5, last_reset_at=0.0)

    acks, shed = pacer.take_report()
    assert len(acks) == 15 and shed == 0


def test_stats_line_reports_true_sent_frames_above_sample_ring_cap_and_shed_count():
    snap = host.ServerStats()
    snap.connected, snap.queued_frames, snap.unacknowledged_frames = 1, 0, 1
    s, b = wired_session()
    try:
        # FrameSample ring buffer caps at 512, while sent_frames delta reflects true 900 frames (90.0/s).
        line = host.stats_line(10, [7.2], [0.5] * 512, [0.4] * 512, snap, 0, {}, s, sent_frames=900, shed_frames=4)
        assert line.startswith('stats: 900 frames (90.0/s) ack p50 7.2 p95 7.2 ms;')
        assert 'queued 0 unacked 1 shed 4;' in line
    finally:
        b.close()
        s.close()


def test_wait_for_event_wakes_immediately_from_event_fd():
    r_fd, w_fd = os.pipe()
    os.set_blocking(r_fd, False)
    try:
        h = android_host(None)
        h.event_fd = r_fd
        t0 = time.monotonic()
        def signal():
            time.sleep(0.005)
            os.write(w_fd, struct.pack('<Q', 1))
        th = threading.Thread(target=signal, daemon=True)
        th.start()
        h.wait_for_event()
        elapsed = time.monotonic() - t0
        th.join(1.0)
        assert elapsed < 0.04, f'wait_for_event took {elapsed:.3f}s instead of waking immediately'
        # Invalid fd falls back to sleep without raising.
        h.event_fd = 999999
        h.wait_for_event()
        assert h.event_fd == -1
    finally:
        os.close(r_fd)
        os.close(w_fd)


def test_pump_sheds_congested_backlog_and_recovers_on_keyframe(monkeypatch):
    video, phone = socket.socketpair()
    s = object.__new__(host.Scrcpy)
    s.video, s.control, s.lock, s.meta, s._size = video, None, threading.Lock(), 0, (872, 1920)
    resets = []
    fake_now = [12.0]
    monkeypatch.setattr(host.time, 'monotonic', lambda: fake_now[0])
    s.reset_video = lambda: resets.append(fake_now[0])

    class CongestedRsh:
        def __init__(self):
            self.frames = []
            self.disconnected = []
            self.unacked = 0
            self.step = 0
            self.reset_drained = False

        def rsh_server_take_ack_samples(self, server, buf, cap):
            if not self.reset_drained:
                self.reset_drained = True
                return 0
            if self.step == 0:
                buf[0].ms = 9.0
                return 1
            if self.step >= 2:
                buf[0].ms = 180.0
                return 1
            return 0

        def rsh_server_snapshot(self, server, snap_ref):
            snap = snap_ref._obj
            snap.queued_frames = 0
            snap.unacknowledged_frames = self.unacked

        def rsh_server_submit(self, server, generation, data, size, width, height, key):
            self.frames.append((key, size))
            self.step += 1
            fake_now[0] += 0.4
            self.unacked = 8 if len(self.frames) < 4 else 1
            return 1

        def rsh_server_disconnect(self, server, generation):
            self.disconnected.append(generation)

    h = android_host(s)
    h.pacer = host.AdaptiveFramePacer(window_s=10, alpha=0.5, drain_window_s=0.3, sustained_s=0.3)
    h._ack_lock = threading.Lock()
    h._ack_buf = (host.AckSample * 64)()
    h.rsh, h.server, h.generation = CongestedRsh(), None, 9

    key_frame = b'\0\0\0\1\x65' + b'K' * 100
    delta_frame = b'\0\0\0\1\x41' + b'P' * 40
    # 1: config, 2: IDR (base RTT 9ms), 3-4: P-frames building sustained standing congestion
    # (180ms ACKs + unacked=8 persisting >= sustained_s), 5: P-frame triggers shed + reset_video,
    # 6: P-frame skipped while awaiting keyframe, 7: fresh IDR recovers.
    stream = [
        (1 << 62, X70_CONFIG),
        ((1 << 61) | 1000, key_frame),
        (12000, delta_frame),
        (24000, delta_frame),
        (36000, delta_frame),
        (48000, delta_frame),
        ((1 << 61) | 60000, key_frame),
    ]
    for flags, payload in stream:
        phone.sendall(struct.pack('>QI', flags, len(payload)) + payload)
    phone.close()

    h.pump(s, 9)
    video.close()
    assert len(resets) == 1
    assert [k for k, _ in h.rsh.frames] == [1, 0, 0, 1]
    acks, shed = h.pacer.take_report()
    assert len(acks) == 3 and shed == 2


def test_adaptive_frame_pacer_does_not_shed_on_periodic_wifi_jitter_that_drains():
    """Reproduces a duty-cycled Wi-Fi link with 109 ms radio blackouts on a 218.5 ms period at
    90 fps: unacked peaks at 10-14 during each blackout and drains to 0-2 in the ON window.
    Transient jitter that drains by itself must never trigger mid-GOP reset_video shedding."""
    pacer = host.AdaptiveFramePacer(window_s=10, alpha=0.25)
    t = 12.0
    interval = 1.0 / 90.0
    shed_calls = 0
    for i in range(450):  # 5 seconds at 90 fps (~23 blackout cycles)
        t += interval
        pacer.observe_frame(t)
        phase_ms = ((i * interval) * 1000.0) % 218.5
        if phase_ms < 109.0:
            # Inside 109 ms Wi-Fi blackout: frames accumulate in flight, no ACKs arrive yet.
            unacked = min(14, int(phase_ms / (interval * 1000.0)) + 1)
        else:
            # ON window opens: burst of ACKs arrives spanning 2 ms..130 ms and unacked drains to 0-2.
            if i % 3 == 0:
                pacer.observe_acks([2.0, 15.0, 45.0, 95.0, 128.0], now=t)
            unacked = 1 if (i % 2 == 0) else 0
        if pacer.should_shed(queued_frames=0, unacknowledged_frames=unacked, now=t, last_reset_at=0.0):
            shed_calls += 1
    assert shed_calls == 0, f'draining 109 ms Wi-Fi sawtooth triggered {shed_calls} false sheds'


def test_adaptive_frame_pacer_does_not_shed_idle_stream_on_jitter_spike():
    """Reproduces a low-FPS idle stream (~11 fps, ack p50 67.8 p95 196.2 ms, queued 0):
    idle traffic must not false-shed on a single Wi-Fi spike."""
    pacer = host.AdaptiveFramePacer(window_s=10, alpha=0.25)
    t = 1.0
    for i in range(50):
        t += 0.095  # ~11 fps idle
        pacer.observe_frame(t)
        pacer.observe_acks([30.0 if i % 2 == 0 else 196.0], now=t)
        assert not pacer.should_shed(queued_frames=0, unacknowledged_frames=3, now=t, last_reset_at=0.0)


def test_adaptive_frame_pacer_sheds_only_after_sustained_standing_congestion():
    """Real standing bufferbloat (unacked stays above budget continuously without draining and
    even recent minimum ACK stays elevated) sheds once, respects cooldown, and stops once cleared."""
    pacer = host.AdaptiveFramePacer(window_s=10, alpha=0.5)
    t = 1.0
    for i in range(20):
        t += 1.0 / 90.0
        pacer.observe_frame(t)
    pacer.observe_acks([8.0, 9.0, 8.5], now=t)

    # Standing congestion begins: ACKs never drop back to base RTT and unacked stays above budget.
    shed_times = []
    last_reset = float('-inf')
    for i in range(180):  # 2.0 s of unbroken congestion
        t += 1.0 / 90.0
        pacer.observe_frame(t)
        if i % 5 == 0:
            pacer.observe_acks([220.0 + i * 2.0], now=t)
        if pacer.should_shed(queued_frames=0, unacknowledged_frames=24, now=t, last_reset_at=last_reset):
            shed_times.append(t)
            last_reset = t
    assert len(shed_times) == 1, f'expected exactly 1 shed after sustained congestion, got {len(shed_times)}'
    # Must not shed immediately on the very first congested frame (< 0.8 s).
    assert shed_times[0] - (1.0 + 20 / 90.0) >= 0.85

    # Once congestion drains, shedding stops.
    t += 0.2
    assert not pacer.should_shed(queued_frames=0, unacknowledged_frames=1, now=t, last_reset_at=last_reset)


def test_pump_does_not_reset_scrcpy_during_draining_wifi_sawtooth(monkeypatch):
    """End-to-end pump() over 180 frames with a draining 109 ms Wi-Fi sawtooth must submit all
    frames with 0 scrcpy reset_video() calls and 0 shed frames."""
    video, phone = socket.socketpair()
    s = object.__new__(host.Scrcpy)
    s.video, s.control, s.lock, s.meta, s._size = video, None, threading.Lock(), 0, (872, 1920)
    resets = []
    s.reset_video = lambda: resets.append(1)

    fake_now = [100.0]
    monkeypatch.setattr(host.time, 'monotonic', lambda: fake_now[0])

    class SawtoothRsh:
        def __init__(self):
            self.frames = []
            self.disconnected = []
            self.step = 0
            self.pending_acks = []

        def rsh_server_take_ack_samples(self, server, buf, cap):
            n = min(len(self.pending_acks), cap)
            for i in range(n):
                buf[i].ms = self.pending_acks[i]
            self.pending_acks = self.pending_acks[n:]
            return n

        def rsh_server_snapshot(self, server, snap_ref):
            snap = snap_ref._obj
            snap.queued_frames = 0
            phase_ms = (self.step * (1000.0 / 90.0)) % 218.5
            snap.unacknowledged_frames = min(13, int(phase_ms / 11.1) + 1) if phase_ms < 109.0 else 1

        def rsh_server_submit(self, server, generation, data, size, width, height, key):
            self.frames.append((key, size))
            self.step += 1
            fake_now[0] += 1.0 / 90.0
            phase_ms = (self.step * (1000.0 / 90.0)) % 218.5
            if phase_ms >= 109.0:
                self.pending_acks.extend([2.0, 35.0, 125.0])
            return 1

        def rsh_server_disconnect(self, server, generation):
            self.disconnected.append(generation)

    h = android_host(s)
    h.pacer = host.AdaptiveFramePacer(window_s=10, alpha=0.25)
    h._ack_lock = threading.Lock()
    h._ack_buf = (host.AckSample * 256)()
    h.rsh, h.server, h.generation = SawtoothRsh(), None, 11

    key_frame = b'\0\0\0\1\x65' + b'K' * 100
    delta_frame = b'\0\0\0\1\x41' + b'P' * 40
    stream = [(1 << 62, X70_CONFIG), ((1 << 61) | 1000, key_frame)]
    stream += [(1000 + i * 11111, delta_frame) for i in range(1, 180)]
    for flags, payload in stream:
        phone.sendall(struct.pack('>QI', flags, len(payload)) + payload)
    phone.close()

    h.pump(s, 11)
    video.close()
    acks, shed = h.pacer.take_report()
    assert resets == [], f'unexpected scrcpy reset_video calls: {len(resets)}'
    assert shed == 0, f'unexpected shed frames: {shed}'
    assert len(h.rsh.frames) == 180


def test_adaptive_frame_pacer_does_not_shed_on_idle_to_active_ramp_or_brief_queue_burst():
    """Transitioning from 10 fps idle to 90 fps active scroll during a 109 ms Wi-Fi blackout can
    briefly push queued_frames to 4-8 and unacked to 7-12 before draining. Never trigger mid-GOP
    reset_video on a brief burst."""
    pacer = host.AdaptiveFramePacer(window_s=10, alpha=0.25)
    t = 12.0
    # 5 s of low-fps idle over 109 ms Wi-Fi sawtooth
    for i in range(40):
        t += 0.125
        pacer.observe_frame(t)
        ack = 128.0 if (i % 2 == 0) else 12.0
        pacer.observe_acks([ack], now=t)
        assert not pacer.should_shed(queued_frames=0, unacknowledged_frames=2, now=t, last_reset_at=float('-inf'))

    # Sudden jump to 90 fps active scroll with a 150 ms blackout causing queued_frames=6 and unacked=10
    shed_count = 0
    for i in range(15):  # 167 ms burst
        t += 1.0 / 90.0
        pacer.observe_frame(t)
        q = 6 if 3 <= i <= 11 else 0
        if pacer.should_shed(queued_frames=q, unacknowledged_frames=10, now=t, last_reset_at=float('-inf')):
            shed_count += 1
    assert shed_count == 0, f'false shed {shed_count} times on brief idle->active queue burst'

    # Even if queued_frames hits 6 on a keyframe, never shed a keyframe.
    t += 1.0 / 90.0
    assert not pacer.should_shed(queued_frames=6, unacknowledged_frames=10, now=t, last_reset_at=float('-inf'), is_key=True)


def test_adaptive_frame_pacer_sheds_on_sustained_queue_or_hard_queue_cap():
    """Sustained queued_frames >= MAX_QUEUED_FRAMES past the congestion window OR reaching the
    hard queue cap near rsh_server's 32-frame limit must still shed to prevent unbounded lag."""
    pacer = host.AdaptiveFramePacer(window_s=10, alpha=0.25)
    t = 1.0
    for _ in range(15):
        t += 1.0 / 60.0
        pacer.observe_frame(t)
        pacer.observe_acks([11.0], now=t)

    # Boundary below MAX_QUEUED_FRAMES (3) never sheds without inflight congestion.
    assert not pacer.should_shed(queued_frames=host.MAX_QUEUED_FRAMES - 1, unacknowledged_frames=2,
                                 now=t + 2.0, last_reset_at=float('-inf'))
    # Boundary below HARD_QUEUED_FRAMES (23) waits for sustained_s rather than shedding immediately.
    assert not pacer.should_shed(queued_frames=host.HARD_QUEUED_FRAMES - 1, unacknowledged_frames=2,
                                 now=t + 2.1, last_reset_at=float('-inf'))
    # clear_congestion() resets the sustained timer so a subsequent excess starts a fresh window
    # (without clear_congestion, (t + 3.05) - (t + 2.1) == 0.95 >= 0.9 would shed here).
    pacer.clear_congestion()
    assert not pacer.should_shed(queued_frames=host.MAX_QUEUED_FRAMES, unacknowledged_frames=2,
                                 now=t + 2.5, last_reset_at=float('-inf'))
    assert not pacer.should_shed(queued_frames=host.MAX_QUEUED_FRAMES, unacknowledged_frames=2,
                                 now=t + 3.05, last_reset_at=float('-inf'))

    # Hard queue cap sheds immediately on P-frames (never on keyframes).
    assert not pacer.should_shed(queued_frames=host.HARD_QUEUED_FRAMES, unacknowledged_frames=12,
                                 now=t + 3.1, last_reset_at=float('-inf'), is_key=True)
    assert pacer.should_shed(queued_frames=host.HARD_QUEUED_FRAMES, unacknowledged_frames=12,
                             now=t + 3.1, last_reset_at=float('-inf'), is_key=False)

    # Moderate queued_frames == MAX_QUEUED_FRAMES resets timer if queue drains mid-window, and
    # sheds only after persisting continuously across sustained_s.
    pacer2 = host.AdaptiveFramePacer(window_s=10, alpha=0.25)
    assert not pacer2.should_shed(queued_frames=host.MAX_QUEUED_FRAMES, unacknowledged_frames=2, now=1.0, last_reset_at=float('-inf'))
    assert not pacer2.should_shed(queued_frames=host.MAX_QUEUED_FRAMES, unacknowledged_frames=2, now=1.6, last_reset_at=float('-inf'))
    assert not pacer2.should_shed(queued_frames=0, unacknowledged_frames=2, now=1.7, last_reset_at=float('-inf'))
    assert not pacer2.should_shed(queued_frames=host.MAX_QUEUED_FRAMES, unacknowledged_frames=2, now=2.0, last_reset_at=float('-inf'))
    assert not pacer2.should_shed(queued_frames=host.MAX_QUEUED_FRAMES, unacknowledged_frames=2, now=2.5, last_reset_at=float('-inf'))
    assert pacer2.should_shed(queued_frames=host.MAX_QUEUED_FRAMES, unacknowledged_frames=2, now=2.95, last_reset_at=float('-inf'))
