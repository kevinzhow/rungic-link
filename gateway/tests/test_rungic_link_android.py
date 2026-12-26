# SPDX-License-Identifier: MIT
"""Android's screen beyond its picture (docs/124 §7, docs/123 §7a), offline: the gateway's
android.rotate / android.clipboard(.set) through rungic-android-host's control socket, for the viewing
computer only; android.files.list and the rl-file/1 stream against a stand-in device backend, over
real TLS on 127.0.0.1. The host's own tests (keys, typing, scrcpy messages) are test_rungic_android_host.py."""
import asyncio
import importlib.machinery
import importlib.util
import json
import os
import socket
import sys
import tempfile
import threading
import time
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'gateway/tests'))
sys.path.insert(0, str(ROOT / 'gateway/tests/support'))
sys.path.insert(0, str(ROOT / 'gateway'))
sys.path.insert(0, str(ROOT / 'gateway/platform'))
import rungic_platform_transport  # noqa: E402
from rungic_link import backends, pairing, protocol  # noqa: E402
from rungic_link.client import Client, LinkFailure  # noqa: E402
from rungic_link.gateway import Backends  # noqa: E402
from test_rungic_link import AndroidPhone, Running, home, make_gateway  # noqa: E402,F401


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
    h.session, h.buttons, h.held = session, 0, {}
    h.typing = host.Typing(h.type_text, settle=0.01)
    h.watchers, h.watch_lock = set(), threading.Lock()
    h.inputs = host.InputCounts()
    return h


# ---- rungic-android-host's control socket ----------------------------------------------------------
def wait_for(predicate, timeout=2.0):
    deadline = time.monotonic() + timeout
    while not predicate():
        assert time.monotonic() < deadline
        time.sleep(0.01)


# covers: desktop.rungic-link-android/E6
def test_the_control_socket_serves_the_viewer_session_and_pushes_the_phone_clipboard(tmp_path):
    session = Session()
    h = android_host(None)
    path = Path(tempfile.mkdtemp(prefix='rah-')) / 'c.sock'
    server = host.ControlServer(h, path)
    try:
        assert os.stat(path).st_mode & 0o777 == 0o600
        android = backends.AndroidBackend(control=path)
        with pytest.raises(protocol.LinkError) as caught:
            android.rotate()
        assert caught.value.code == 'unavailable' and caught.value.message == backends.NO_VIEW
        h.session = session
        android.rotate()
        android.clipboard_set('from the Mac', paste=True)
        assert session.calls == [('rotate',), ('clipboard', 'from the Mac', True)]

        async def follow():
            got = []
            async for text in android.watch():
                got.append(text)
                if len(got) == 2:
                    return got
        loop = asyncio.new_event_loop()
        task = loop.create_task(follow())

        def phone():
            wait_for(lambda: h.watchers)
            h.clipboard_changed('first')
            h.clipboard_changed('第二')
        threading.Thread(target=phone, daemon=True).start()
        assert loop.run_until_complete(asyncio.wait_for(task, 5)) == ['first', '第二']
        loop.run_until_complete(loop.shutdown_asyncgens())          # closes the watch connection
        loop.close()
        wait_for(lambda: not h.watchers)
    finally:
        server.close()


# ---- the gateway -----------------------------------------------------------------------------------
class Device:
    """rungic_platform_transport with the device backend's files (docs/124 §7.4): files-list answers
    `listing`; files-read sends `content` after its header; files-write keeps what it receives and
    answers `written`. Requests are recorded."""

    def __init__(self, listing=None, content=b'', written=None, header=None):
        self.listing, self.content, self.written, self.header = listing, content, written, header
        self.requests, self.received = [], bytearray()
        self.done = threading.Event()

    def request(self, data, timeout, **kwargs):
        self.requests.append(data)
        return self.listing if data['op'] == 'files-list' else AndroidPhone().request(data, timeout)

    def open_device(self, data, timeout=30):
        self.requests.append(data)
        ours, theirs = socket.socketpair()

        def serve():
            try:
                answer()
            except OSError:
                pass                                  # the gateway hung up first (an error header)
            self.done.set()

        def answer():
            with theirs:
                if data['op'] == 'files-read':
                    theirs.sendall(json.dumps(self.header or {'ok': True, 'name': data['path'].rsplit('/', 1)[-1],
                                                              'size': len(self.content)}).encode() + b'\n')
                    theirs.sendall(self.content)
                else:
                    while len(self.received) < data['size']:
                        chunk = theirs.recv(65536)
                        if not chunk:
                            return                    # cut short: the backend deletes its partial file
                        self.received += chunk
                    theirs.sendall(json.dumps(self.written).encode() + b'\n')
        threading.Thread(target=serve, daemon=True).start()
        return ours


def file_stream(client, where, header, body=b''):
    connection, reply = client.stream(where, protocol.ALPN_FILE, header)
    return connection, reply


def read_all(connection, size):
    data = bytearray(connection.take_rest())
    while len(data) < size:
        chunk = connection.sock.recv(65536)
        if not chunk:
            break
        data += chunk
    return bytes(data)


# covers: desktop.rungic-link-android/E6
def test_clipboard_and_rotation_belong_to_the_computer_viewing_android_only(home):
    root, paths = home
    echo = socket.create_server(('127.0.0.1', 0))

    def serve():
        while True:
            try:
                conn, _ = echo.accept()
            except OSError:
                return
            threading.Thread(target=lambda c=conn: [c.sendall(d) for d in iter(lambda: c.recv(65536), b'')], daemon=True).start()
    threading.Thread(target=serve, daemon=True).start()
    session = Session()
    h = android_host(session)
    control = Path(tempfile.mkdtemp(prefix='rah-')) / 'c.sock'
    server = host.ControlServer(h, control)
    android = backends.AndroidBackend(control=control)
    phone = AndroidPhone()
    gateway = make_gateway(paths, Backends(desktop=backends.DesktopBackend(module=phone), android=android),
                           confirmer=pairing.AutoConfirmer(), android_rdp=echo.getsockname())
    try:
        with Running(gateway) as running:
            viewer, other = Client(root / 'viewer'), Client(root / 'other')
            viewer.pair(running.where, 'viewer')
            other.pair(running.where, 'other')
            v_ctl, _ = viewer.control(running.where)
            o_ctl, _ = other.control(running.where)
            with pytest.raises(LinkFailure) as caught:
                viewer.request(v_ctl, 1, 'android.rotate')
            assert caught.value.code == 'unavailable', 'nobody views Android yet'
            stream, reply = viewer.stream(running.where, protocol.ALPN_RDP, {'screen': 'android'})
            assert reply == {'ok': True}
            viewer.request(v_ctl, 2, 'android.rotate')
            viewer.request(v_ctl, 3, 'android.clipboard.set', text='copied on the Mac', paste=True)
            assert session.calls == [('rotate',), ('clipboard', 'copied on the Mac', True)]
            with pytest.raises(LinkFailure) as caught:
                other.request(o_ctl, 1, 'android.clipboard.set', text='not yours')
            assert caught.value.code == 'unavailable'
            with pytest.raises(LinkFailure) as caught:
                viewer.request(v_ctl, 4, 'android.clipboard.set', text='x' * (1 << 18))
            assert caught.value.code == 'invalid'
            wait_for(lambda: h.watchers, 5)
            h.clipboard_changed('copied on the phone')
            event = v_ctl.receive()
            assert event == {'event': 'android.clipboard', 'text': 'copied on the phone'}
            # The other computer got nothing: its next frame is the answer to its next request.
            other.request(o_ctl, 2, 'desktop.screens')
            stream.close()
            wait_for(lambda: gateway.android_viewer is None, 5)
            wait_for(lambda: not h.watchers, 5)
            with pytest.raises(LinkFailure) as caught:
                viewer.request(v_ctl, 5, 'android.rotate')
            assert caught.value.code == 'unavailable', 'the picture closed: no more clipboard or rotation'
            assert session.calls == [('rotate',), ('clipboard', 'copied on the Mac', True)]
            v_ctl.close()
            o_ctl.close()
            log = (paths.actions).read_text()
            assert 'copied' not in log, 'clipboard text is never logged'
    finally:
        server.close()
        echo.close()


# covers: desktop.rungic-link-android/E7
def test_listing_the_shared_storage_stays_inside_it(home):
    root, paths = home
    listing = {'path': 'DCIM', 'entries': [{'name': 'Camera', 'dir': True, 'size': 0, 'mtime': 1}], 'truncated': False}
    device = Device(listing=listing)
    gateway = make_gateway(paths, Backends(android=backends.AndroidBackend(module=device)),
                           confirmer=pairing.AutoConfirmer())
    with Running(gateway) as running:
        client = Client(root / 'c')
        client.pair(running.where, 'mac')
        ctl, _ = client.control(running.where)
        reply = client.request(ctl, 1, 'android.files.list', path='/DCIM/')
        assert {k: reply[k] for k in ('path', 'entries', 'truncated')} == listing
        assert device.requests == [{'op': 'files-list', 'path': 'DCIM'}]
        for bad in ('../etc', 'a/./b', 'Android/data/x', 'android/OBB', 'a\0b', 7):
            with pytest.raises(LinkFailure) as caught:
                client.request(ctl, 2, 'android.files.list', path=bad)
            assert caught.value.code == 'invalid', bad
        device.listing = {'error': 'not_found: DCIM/Nope'}
        with pytest.raises(LinkFailure) as caught:
            client.request(ctl, 3, 'android.files.list', path='DCIM/Nope')
        assert caught.value.code == 'not_found'
        ctl.close()


# covers: desktop.rungic-link-android/E7
def test_a_dropped_file_goes_to_the_device_backend_and_its_result_comes_back(home):
    root, paths = home
    device = Device(written={'ok': True, 'path': 'Download/report (1).pdf'})
    gateway = make_gateway(paths, Backends(android=backends.AndroidBackend(module=device)),
                           confirmer=pairing.AutoConfirmer())
    with Running(gateway) as running:
        client = Client(root / 'c')
        client.pair(running.where, 'mac')
        body = os.urandom(300000)
        connection, reply = client.stream(running.where, protocol.ALPN_FILE,
                                          {'op': 'push', 'name': 'report.pdf', 'size': len(body), 'target': 'download'})
        assert reply == {'ok': True}
        connection.sock.sendall(body)
        assert connection.receive() == {'ok': True, 'target': 'download', 'path': 'Download/report (1).pdf'}
        connection.close()
        assert bytes(device.received) == body
        assert device.requests == [{'op': 'files-write', 'name': 'report.pdf', 'size': len(body), 'target': 'download'}]
        # An APK to install: the device's refusal comes back as `failed` with pm's reason.
        device.received, device.written = bytearray(), {'error': 'Failure [INSTALL_FAILED_VERSION_DOWNGRADE]'}
        connection, _ = client.stream(running.where, protocol.ALPN_FILE,
                                      {'op': 'push', 'name': 'app.APK', 'size': 3, 'target': 'install'})
        connection.sock.sendall(b'PK\x03')
        answer = connection.receive()
        assert answer['ok'] is False and answer['error']['code'] == 'failed'
        assert 'INSTALL_FAILED_VERSION_DOWNGRADE' in answer['error']['message']
        connection.close()
        for header, code in (({'op': 'push', 'name': 'a.txt', 'size': 1, 'target': 'install'}, 'invalid'),
                             ({'op': 'push', 'name': '', 'size': 1}, 'invalid'),
                             ({'op': 'push', 'name': 'a', 'size': -1}, 'invalid'),
                             ({'op': 'push', 'name': 'a', 'size': 1, 'target': 'system'}, 'invalid'),
                             ({'op': 'delete', 'path': 'a'}, 'invalid')):
            with pytest.raises(LinkFailure) as caught:
                client.stream(running.where, protocol.ALPN_FILE, header)
            assert caught.value.code == code, header
        # Cut short: the device backend sees the end before the size and drops the file.
        device.done.clear()
        connection, _ = client.stream(running.where, protocol.ALPN_FILE, {'op': 'push', 'name': 'big', 'size': 1000})
        connection.sock.sendall(b'x' * 10)
        connection.close()
        assert device.done.wait(5)
        actions = paths.actions.read_text()
        assert 'android.push' in actions and 'report' not in actions, 'sizes and targets only, no file names'


# covers: desktop.rungic-link-android/E7
def test_a_file_is_pulled_whole_and_the_stream_needs_the_android_grant(home):
    root, paths = home
    content = os.urandom(250000)
    device = Device(content=content)
    gateway = make_gateway(paths, Backends(android=backends.AndroidBackend(module=device)),
                           confirmer=pairing.AutoConfirmer())
    with Running(gateway) as running:
        client = Client(root / 'c')
        client.pair(running.where, 'mac')
        connection, reply = client.stream(running.where, protocol.ALPN_FILE, {'op': 'pull', 'path': 'DCIM/a.jpg'})
        assert reply == {'ok': True, 'name': 'a.jpg', 'size': len(content)}
        assert read_all(connection, len(content)) == content
        connection.close()
        for path in ('', '../x', 'Android/obb/game.obb'):
            with pytest.raises(LinkFailure) as caught:
                client.stream(running.where, protocol.ALPN_FILE, {'op': 'pull', 'path': path})
            assert caught.value.code == 'invalid', path
        device.header = {'error': 'not_found: DCIM/b.jpg'}
        with pytest.raises(LinkFailure) as caught:
            client.stream(running.where, protocol.ALPN_FILE, {'op': 'pull', 'path': 'DCIM/b.jpg'})
        assert caught.value.code == 'not_found'
        gateway.confirmer = pairing.AutoConfirmer(grants=['desktop'])
        linux_only = Client(root / 'linux-only')
        linux_only.pair(running.where, 'linux only')
        with pytest.raises(LinkFailure) as caught:
            linux_only.stream(running.where, protocol.ALPN_FILE, {'op': 'pull', 'path': 'DCIM/a.jpg'})
        assert caught.value.code == 'not_granted'


# covers: desktop.rungic-link-android/E7
def test_streaming_device_requests_go_to_the_device_backend_only():
    assert rungic_platform_transport.STREAM_OPS <= rungic_platform_transport.DEVICE_OPS
    assert rungic_platform_transport.endpoint({'op': 'files-read'}) == rungic_platform_transport.DEVICE_DEFAULT
    with pytest.raises(ValueError):
        rungic_platform_transport.open_device({'op': 'files-list'})
    path = Path(tempfile.mkdtemp(prefix='rdv-')) / 'device.sock'
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(str(path))
    server.listen(1)
    os.environ['RUNGIC_DEVICE_SOCKET'] = str(path)
    try:
        sock = rungic_platform_transport.open_device({'op': 'files-write', 'name': 'a', 'size': 1, 'target': 'download'})
        conn, _ = server.accept()
        assert json.loads(conn.makefile('rb').readline()) == {'op': 'files-write', 'name': 'a', 'size': 1, 'target': 'download'}
        sock.close()
        conn.close()
    finally:
        del os.environ['RUNGIC_DEVICE_SOCKET']
        server.close()


def test_desktop_backend_answers_detects_loopback_listener_without_dummy_connect():
    """Probing whether rungic-android-host is listening on 127.0.0.1 must not open-and-close
    a dummy TCP connection to FreeRDP (which triggers ERRCONNECT_CONNECT_TRANSPORT_FAILED)."""
    if not os.access('/proc/net/tcp', os.R_OK):
        pytest.skip('/proc/net/tcp not readable on this platform')
    server = socket.create_server(('127.0.0.1', 0))
    server.setblocking(False)
    port = server.getsockname()[1]
    try:
        assert backends.DesktopBackend.answers(('127.0.0.1', port)) is True
        # No client connection should have arrived at the listener.
        with pytest.raises(BlockingIOError):
            server.accept()
    finally:
        server.close()
    assert backends.DesktopBackend.answers(('127.0.0.1', port)) is False


def test_desktop_backend_answers_proc_tcp_variants_and_fallback(monkeypatch):
    """Covers wildcard 0.0.0.0, non-LISTEN states, dual-stack IPv6 (:: / ::ffff:127.0.0.1),
    and fallback to socket.create_connection when /proc/net/tcp is unavailable."""
    port = 47391
    port_hex = f'{port:04X}'
    packed = int.from_bytes(socket.inet_aton('127.0.0.1'), sys.byteorder)
    v4mapped = int.from_bytes(b'\x00\x00\xff\xff', sys.byteorder)
    orig_read_text = backends.Path.read_text

    def stub_proc(tcp4_text, tcp6_text=''):
        def fake_read(self, *args, **kwargs):
            if str(self) == '/proc/net/tcp':
                if isinstance(tcp4_text, Exception):
                    raise tcp4_text
                return tcp4_text
            if str(self) == '/proc/net/tcp6':
                if isinstance(tcp6_text, Exception):
                    raise tcp6_text
                return tcp6_text
            return orig_read_text(self, *args, **kwargs)
        monkeypatch.setattr(backends.Path, 'read_text', fake_read)

    # Non-LISTEN states (01 ESTABLISHED, 06 TIME_WAIT) on the port must return False.
    stub_proc(f'hdr\n  0: {packed:08X}:{port_hex} 00000000:0000 01\n  1: 00000000:{port_hex} 00000000:0000 06\n', 'hdr\n')
    assert backends.DesktopBackend.answers(('127.0.0.1', port)) is False

    # Wildcard 0.0.0.0 LISTEN matches.
    stub_proc(f'hdr\n  0: 00000000:{port_hex} 00000000:0000 0A\n', 'hdr\n')
    assert backends.DesktopBackend.answers(('127.0.0.1', port)) is True

    # Dual-stack IPv6 :: LISTEN matches via /proc/net/tcp6.
    stub_proc('hdr\n', f'hdr\n  0: 00000000000000000000000000000000:{port_hex} 00000000000000000000000000000000:0000 0A\n')
    assert backends.DesktopBackend.answers(('127.0.0.1', port)) is True

    # IPv4-mapped IPv6 ::ffff:127.0.0.1 LISTEN matches via /proc/net/tcp6.
    stub_proc('hdr\n', f'hdr\n  0: 0000000000000000{v4mapped:08X}{packed:08X}:{port_hex} 00000000000000000000000000000000:0000 0A\n')
    assert backends.DesktopBackend.answers(('127.0.0.1', port)) is True

    # Missing /proc/net/tcp falls back to socket.create_connection.
    stub_proc(FileNotFoundError('/proc/net/tcp'))
    server = socket.create_server(('127.0.0.1', 0))
    try:
        assert backends.DesktopBackend.answers(('127.0.0.1', server.getsockname()[1])) is True
    finally:
        server.close()
