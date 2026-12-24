# SPDX-License-Identifier: MIT
"""网关模式 (docs/123 §10), offline: the gateway's phone link (rungic_link/phone_link.py) over real TLS 1.3
on 127.0.0.1, with a Python stand-in for the Rungic helper app that dials out, registers, keeps the
control connection and relays streams to stand-ins of the phone's services. The helper's side of the
rl-phone ALPNs is specified in Rungic's gateway-mode design.

Only the end-to-end request through Rungic's own client (rungic_services and rungic_platform_transport,
the token's handshake through the link) needs RUNGIC_SRC, a Rungic checkout whose rungic_services has the
link (RUNGIC_SERVICES_LINK); it is skipped without one. The other tests speak the services link's one
request line themselves. Rungic's host tool rungic-gateway (install, serve, the cable follower) is
tested in Rungic, with the tool."""
import asyncio
import base64
import hashlib
import json
import logging
import os
import secrets
import socket
import ssl
import stat
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'gateway/tests/support'))
sys.path.insert(0, str(ROOT / 'gateway'))
import rungic  # noqa: E402
from rungic_link import backends, pairing, phone_link, protocol  # noqa: E402
from rungic_link.client import Client, LinkFailure  # noqa: E402
from rungic_link.gateway import Backends, Gateway  # noqa: E402
from rungic_link.identity import Paths, cert_id  # noqa: E402

transport = services = None
if rungic.source():
    sys.path.insert(0, str(rungic.source() / 'shared/platform'))
    try:
        import rungic_platform_transport as transport  # noqa: E402
        import rungic_services as services  # noqa: E402
    except ImportError:
        transport = services = None
# Rungic's client side of 网关模式: rungic_services through RUNGIC_SERVICES_LINK, the transport without a
# platform bridge beside the gateway.
needs_link = pytest.mark.skipif(not (hasattr(services, 'through_link') and hasattr(transport, 'DEVICE_ONLY')),
                                reason='needs RUNGIC_SRC: a Rungic checkout whose rungic_services has the 网关模式 link')

TOKEN = b'Xq3v-0123456789abcdefghijklmnopqrstuvwxyzAB'      # 43 characters of base64url, as the phone makes one
# The phone's four services on its 127.0.0.1 (phone_link.SERVICES; Rungic's rungic_services.PORTS): the
# helper stand-in connects these, and the tests point them at their own stand-ins.
PORTS = {'com.rungic.calls.v1': 24860, 'com.rungic.device.v1': 24861, 'com.rungic.clipboard.v1': 24862,
         'scrcpy_72756e67': 24863}
REGISTER_VECTOR = '575980'         # 登记's digits on test_rungic_link.py's vector inputs; the helper's tests pin it too
PHONE_VARIABLES = ('RUNGIC_PHONE_LINK', 'RUNGIC_SERVICES_LINK', 'RUNGIC_SERVICES_TOKEN_FILE', 'RUNGIC_PLATFORM_SOCKET',
                   'RUNGIC_DEVICE_SOCKET')


def helper_identity(folder):
    """A certificate as the helper makes it: P-256, self-signed, CA:TRUE, keyCertSign (OpenSSL takes it as a
    trust anchor)."""
    folder.mkdir(parents=True, exist_ok=True)
    key, cert = folder / 'key.pem', folder / 'cert.pem'
    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256', '-nodes',
                    '-days', '36500', '-subj', '/CN=rungic-helper', '-keyout', str(key), '-out', str(cert),
                    '-addext', 'basicConstraints=critical,CA:TRUE',
                    '-addext', 'keyUsage=critical,digitalSignature,keyCertSign'],
                   check=True, capture_output=True, timeout=60)
    return key, cert, ssl.PEM_cert_to_DER_cert(cert.read_text())


class Line:
    """One TLS connection of the helper: JSON lines, the gateway's certificate id."""

    def __init__(self, sock):
        self.sock, self.stream = sock, sock.makefile('rb')
        self.gateway_id = cert_id(sock.getpeercert(binary_form=True))
        self.alpn = sock.selected_alpn_protocol()
        self.lock = threading.Lock()

    def send(self, obj):
        with self.lock:
            self.sock.sendall(protocol.encode(obj))

    def receive(self):
        line = self.stream.readline()
        if not line:
            raise ConnectionError('closed')
        return json.loads(line)

    def close(self):
        try:
            self.sock.shutdown(socket.SHUT_RDWR)       # a reader's makefile would keep the connection open
        except OSError:
            pass
        try:
            self.sock.close()
        except OSError:
            pass


class Helper:
    """The Rungic helper app's side of the rl-phone ALPNs, as small as the tests need."""

    def __init__(self, folder, where, token=TOKEN, name='X70'):
        self.key, self.cert, self.der = helper_identity(folder)
        self.where, self.token, self.name = where, token, name
        self.id = cert_id(self.der)
        self.gateway_id = None
        self.events, self.control_line = [], None
        self.idle, self.streams = [], []
        self.stopped = threading.Event()

    def connect(self, alpn, certificate=True):
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.minimum_version = ssl.TLSVersion.TLSv1_3
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE           # the gateway is checked by its pinned id below
        context.set_alpn_protocols([alpn])
        if certificate:
            context.load_cert_chain(self.cert, self.key)
        raw = socket.create_connection(self.where, timeout=10)
        line = Line(context.wrap_socket(raw))
        if self.gateway_id and line.gateway_id != self.gateway_id:
            line.close()
            raise LinkFailure('wrong_gateway', 'not the registered gateway')
        return line

    @staticmethod
    def ask(line, request_id, op, **fields):
        line.send({'id': request_id, 'op': op, **fields})
        while True:
            frame = line.receive()
            if frame.get('id') == request_id or (frame.get('id') is None and frame.get('ok') is False):
                return frame

    def register(self, agree=True, commit=None):
        """登记; returns (code shown here, last answer)."""
        line = self.connect(phone_link.ALPN_REGISTER, certificate=False)
        try:
            info = self.ask(line, 1, 'info')
            assert info['ok'] and info['gatewayId'] == line.gateway_id
            n_h = secrets.token_bytes(32)
            begun = self.ask(line, 2, 'register.begin', name=self.name, model='motorola X70',
                             cert=base64.b64encode(self.der).decode(), commit=commit or pairing.commitment(n_h))
            if not begun['ok']:
                return None, begun
            n_g = bytes.fromhex(begun['nonce'])
            revealed = self.ask(line, 3, 'register.reveal', nonce=n_h.hex())
            if not revealed['ok']:
                return None, revealed
            code = phone_link.register_code(bytes.fromhex(line.gateway_id), bytes.fromhex(self.id), n_g, n_h)
            if not agree:
                return code, None
            done = self.ask(line, 4, 'register.confirm')
            if done['ok']:
                self.gateway_id = line.gateway_id
            return code, done
        finally:
            line.close()

    def control(self, via='wifi', token_hash='auto', dial=2):
        line = self.connect(phone_link.ALPN_PHONE)
        if token_hash == 'auto':
            token_hash = hashlib.sha256(self.token).hexdigest()
        line.send({'id': 1, 'op': 'hello', 'name': self.name, 'model': 'motorola X70', 'via': via,
                   'tokenHash': token_hash, 'helper': 'test'})
        hello = line.receive()
        if not hello.get('ok'):
            line.close()
            return None, hello
        if hello['sendToken']:
            assert self.ask(line, 2, 'token', token=self.token.decode())['ok']
        self.control_line = line
        threading.Thread(target=self.follow, args=(line,), daemon=True).start()
        for _ in range(dial):
            self.dial()
        return line, hello

    def request(self, op, **fields):
        """A request on the control connection once follow() reads it: the answer from the events."""
        self.counter = getattr(self, 'counter', 100) + 1
        number_ = self.counter
        self.control_line.send({'id': number_, 'op': op, **fields})
        assert wait_for(lambda: any(e.get('id') == number_ for e in self.events))
        return next(e for e in self.events if e.get('id') == number_)

    def follow(self, line):
        try:
            while True:
                frame = line.receive()
                if frame.get('op') == 'ping' and 'id' not in frame:
                    line.send({'op': 'pong'})
                elif frame.get('event') == 'streams':
                    for _ in range(frame['want']):
                        self.dial()
                else:
                    self.events.append(frame)
        except (ConnectionError, OSError, ValueError):
            self.events.append({'closed': True})

    def dial(self):
        line = self.connect(phone_link.ALPN_DATA)
        self.idle.append(line)
        threading.Thread(target=self.serve_data, args=(line,), daemon=True).start()

    def serve_data(self, line):
        try:
            asked = line.receive()
        except (ConnectionError, OSError, ValueError):
            return
        self.idle.remove(line)
        self.streams.append(asked)
        name = asked.get('open')
        if name not in PORTS:
            line.send({'ok': False, 'error': 'unknown_service'})
            line.close()
            return
        try:
            local = socket.create_connection(('127.0.0.1', PORTS[name]), timeout=3)
        except OSError:
            line.send({'ok': False, 'error': 'not_running'})
            line.close()
            return
        line.send({'ok': True})
        self.dial()                                    # one used, one more dialled

        def pipe(read, write):
            try:
                while data := read(65536):
                    write(data)
            except OSError:
                pass
            for s in (local, line.sock):
                try:
                    s.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
        threading.Thread(target=pipe, args=(line.stream.read1, local.sendall), daemon=True).start()
        pipe(local.recv, line.sock.sendall)
        local.close()
        line.close()


class Running:
    """A gateway in 网关模式 on 127.0.0.1 (a free port) in a thread of its own."""

    def __init__(self, gateway):
        self.gateway = gateway
        self.loop = asyncio.new_event_loop()
        self.thread = threading.Thread(target=self.loop.run_forever, daemon=True)

    def __enter__(self):
        self.thread.start()
        self.run(self.gateway.start())
        return self

    def run(self, coroutine, timeout=20):
        return asyncio.run_coroutine_threadsafe(coroutine, self.loop).result(timeout)

    def __exit__(self, *exc):
        async def finish():
            await self.gateway.close()
            others = [t for t in asyncio.all_tasks() if t is not asyncio.current_task()]
            for task in others:
                task.cancel()
            await asyncio.gather(*others, return_exceptions=True)
        self.run(finish())
        self.loop.call_soon_threadsafe(self.loop.stop)
        self.thread.join(5)
        self.loop.close()

    @property
    def where(self):
        return ('127.0.0.1', self.gateway.port)


@pytest.fixture
def home(monkeypatch):
    with tempfile.TemporaryDirectory(prefix='pl-') as folder:      # short: unix socket paths
        root = Path(folder)
        for name in PHONE_VARIABLES:
            monkeypatch.delenv(name, raising=False)
        monkeypatch.setenv('RUNGIC_PHONE_LINK', str(root / 'phone'))
        monkeypatch.setenv('RUNGIC_SERVICES_LINK', str(root / 'run/phone-link.sock'))
        monkeypatch.setenv('RUNGIC_SERVICES_TOKEN_FILE', str(root / 'phone/token'))
        yield root, Paths(root / 'config', root / 'state', root / 'run')


def make_gateway(paths, **kwargs):
    kwargs.setdefault('sources', [])
    kwargs.setdefault('offered', ('sms', 'calls', 'android'))       # a host without rungic-remote
    kwargs.setdefault('phone_link', lambda g: phone_link.PhoneLink.from_env(g))
    return Gateway(paths, kwargs.pop('backends', None) or Backends(), host='127.0.0.1', port=0, **kwargs)


class Prompt:
    """`rungic-gateway pair-phone` on the control socket: phone.register, then y/N per phone.request."""

    def __init__(self, paths, accept=True, gateway=None):
        self.gateway = gateway
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(str(paths.control))
        self.stream = self.sock.makefile('rb')
        self.accept, self.events = accept, []
        self.sock.sendall(protocol.encode({'id': 1, 'op': 'phone.register'}))
        self.begun = json.loads(self.stream.readline())
        threading.Thread(target=self.answer, daemon=True).start()

    def answer(self):
        try:
            while line := self.stream.readline():
                event = json.loads(line)
                self.events.append(event)
                if event.get('event') == 'phone.request':
                    self.sock.sendall(protocol.encode({'id': 2, 'op': 'phone.answer', 'request': event['request'],
                                                       'accept': self.accept}))
        except OSError:
            pass

    def close(self):
        try:
            self.sock.shutdown(socket.SHUT_RDWR)       # the reading thread's makefile keeps the fd open otherwise
        except OSError:
            pass
        self.sock.close()
        if self.gateway is not None:            # the gateway has seen it go: the next pair-phone is not busy
            assert wait_for(lambda: self.gateway.phone.registrar is None)


def wait_for(condition, timeout=10):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if condition():
            return True
        time.sleep(0.02)
    return False


def registered(root, paths, running):
    helper = Helper(root / 'helper', running.where)
    prompt = Prompt(paths, gateway=running.gateway)
    try:
        code, done = helper.register()
        assert done['ok'], done
        assert wait_for(lambda: any(e.get('event') == 'phone.registered' for e in prompt.events))
    finally:
        prompt.close()
    return helper, code, prompt


# ---------------------------------------------------------------------------------------------------- 登记

# covers: desktop.rungic-link-gateway-mode/E1
def test_registration_shows_the_same_six_digits_on_both_sides_and_keeps_the_phone_private(home):
    root, paths = home
    with Running(make_gateway(paths)) as running:
        helper, code, prompt = registered(root, paths, running)
        request = next(e for e in prompt.events if e.get('event') == 'phone.request')
        assert request['code'] == code and len(code) == 6 and code.isdigit()
        assert request['name'] == 'X70' and request['via'] == 'usb'        # 127.0.0.1: the cable's adb reverse
        assert wait_for(lambda: any(e.get('event') == 'phone.registered' for e in prompt.events))
        phone = json.loads((root / 'phone/phone.json').read_text())
        assert phone['id'] == helper.id and phone['name'] == 'X70'
        assert stat.S_IMODE((root / 'phone/phone.json').stat().st_mode) == 0o600
        assert stat.S_IMODE((root / 'phone').stat().st_mode) == 0o700
        assert helper.gateway_id == running.gateway.phone_id
        # the gateway takes the phone's name when it had none
        assert running.gateway.name == 'X70'
        assert json.loads(paths.settings.read_text())['name'] == 'X70'
        # 登记 has its own label: on the fixed vectors of Link's pairing (test_rungic_link.py) other digits
        gateway_, phone_ = hashlib.sha256(b'phone').digest(), hashlib.sha256(b'mac').digest()
        assert pairing.pair_code(gateway_, phone_, bytes(range(32)), bytes(range(32, 64))) == '821944'
        assert phone_link.register_code(gateway_, phone_, bytes(range(32)), bytes(range(32, 64))) == REGISTER_VECTOR
        assert phone_link.LABEL == b'rungic-link-phone-v1' != pairing.LABEL


# covers: desktop.rungic-link-gateway-mode/E1
def test_registration_refusals(home):
    root, paths = home
    with Running(make_gateway(paths)) as running:
        helper = Helper(root / 'helper', running.where)
        _, answer = helper.register()
        assert answer['error']['code'] == 'not_pairing'                    # nobody ran pair-phone

        prompt = Prompt(paths, accept=False, gateway=running.gateway)
        try:
            _, answer = helper.register()
        finally:
            prompt.close()
        assert answer['error']['code'] == 'declined'                       # N at the gateway's prompt
        assert not (root / 'phone/phone.json').exists()

        prompt = Prompt(paths, gateway=running.gateway)
        try:
            _, answer = helper.register(commit=pairing.commitment(b'x' * 32))
            assert answer['error']['code'] == 'bad_commit'
            assert helper.register()[1]['ok']
            other = Helper(root / 'other', running.where, name='X60')
            _, answer = other.register()
        finally:
            prompt.close()
        assert answer['error']['code'] == 'has_phone' and answer['error']['phone'] == 'X70'


# covers: desktop.rungic-link-gateway-mode/E1
def test_a_phone_that_says_no_leaves_nothing_registered(home):
    root, paths = home
    with Running(make_gateway(paths)) as running:
        prompt = Prompt(paths, gateway=running.gateway)
        try:
            code, answer = Helper(root / 'helper', running.where).register(agree=False)
            assert code and answer is None
            assert wait_for(lambda: any(e.get('event') == 'phone.failed' for e in prompt.events))
        finally:
            prompt.close()
        assert not (root / 'phone/phone.json').exists()


# ---------------------------------------------------------------------------------------------------- streams

# covers: desktop.rungic-link-gateway-mode/E2
def test_the_token_goes_over_only_when_it_differs_and_never_into_the_log(home, caplog):
    root, paths = home
    caplog.set_level(logging.DEBUG)
    with Running(make_gateway(paths)) as running:
        helper, _, _ = registered(root, paths, running)
        line, hello = helper.control(dial=0)
        assert hello['ok'] and hello['sendToken'] is True
        token = root / 'phone/token'
        assert token.read_bytes() == TOKEN + b'\n'
        assert stat.S_IMODE(token.stat().st_mode) == 0o600
        line.close()
        line, hello = helper.control(dial=0)
        assert hello['sendToken'] is False
        line.close()
    assert TOKEN.decode() not in caplog.text and TOKEN.decode() not in (paths.actions.read_text() if paths.actions.exists() else '')


def exactly(conn, n):
    data = b''
    while len(data) < n:
        part = conn.recv(n - len(data))
        if not part:
            raise EOFError('closed')
        data += part
    return data


class Services:
    """The phone's services as the helper reaches them: 127.0.0.1 ports (PORTS), Rungic's token handshake
    (rungic_services.proof), one request line answered by `answer(name, request)` per connection."""

    def __init__(self, monkeypatch, secret, answer):
        self.secret, self.answer = secret, answer
        self.servers, self.requests = {}, []
        for name in PORTS:
            server = socket.create_server(('127.0.0.1', 0))
            self.servers[name] = server
            threading.Thread(target=self.serve, args=(name, server), daemon=True).start()
            monkeypatch.setitem(PORTS, name, server.getsockname()[1])

    def serve(self, name, server):
        while True:
            try:
                conn, _ = server.accept()
            except OSError:
                return
            with conn:
                nc = exactly(conn, 32)
                ns = secrets.token_bytes(32)
                conn.sendall(ns + services.proof(self.secret, b'service', name, nc, ns))
                if exactly(conn, 32) != services.proof(self.secret, b'client', name, nc, ns):
                    continue
                request = json.loads(conn.makefile('rb').readline())
                self.requests.append((name, request))
                conn.sendall(json.dumps(self.answer(name, request)).encode() + b'\n')

    def close(self):
        for server in self.servers.values():
            server.close()


def through_link(name, timeout=5):
    """What Rungic's rungic_services sends first through RUNGIC_SERVICES_LINK (phone_link.services_client
    is the gateway's side): {"service": name} and a newline, one line back. -> (the socket, the reply)."""
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(timeout)
    sock.connect(os.environ[phone_link.SERVICES_LINK_ENV])
    sock.sendall(json.dumps({'service': name}).encode() + b'\n')
    line = b''
    while not line.endswith(b'\n'):        # a byte at a time: what follows the line is the service's
        part = sock.recv(1)
        if not part:
            break
        line += part
    return sock, json.loads(line) if line else None


# covers: desktop.rungic-link-gateway-mode/E2
@needs_link
def test_a_service_request_reaches_the_phone_through_its_link_with_the_token_end_to_end(home, monkeypatch):
    """rungic_services.connect → RUNGIC_SERVICES_LINK → an idle data connection → the helper → the
    phone's 127.0.0.1 service, whose token handshake is checked by the stand-in: only bytes pass."""
    root, paths = home
    monkeypatch.setenv('RUNGIC_PLATFORM_SOCKET', transport.DEVICE_ONLY)     # no platform bridge on this host

    def answer(name, request):
        if request == {'op': 'status'}:
            return {'battery': {'percent': 88, 'plugged': 0}, 'network': {'connected': True, 'transport': 'Wi-Fi'}}
        return {'modem': True, 'sim': 'ready', 'level': 4}
    phone = Services(monkeypatch, TOKEN, answer)
    try:
        with Running(make_gateway(paths)) as running:
            helper, _, _ = registered(root, paths, running)
            helper.control()
            status = backends.DeviceBackend(module=transport).status()
            assert status == {'battery': 88, 'charging': False, 'network': 'wifi', 'signal': 4}
            assert [s['open'] for s in helper.streams] == ['com.rungic.device.v1'] * 2
            assert [n for n, _ in phone.requests] == ['com.rungic.device.v1'] * 2
            assert running.gateway.phone.status()['state'] == 'up'
    finally:
        phone.close()


# covers: desktop.rungic-link-gateway-mode/E2
def test_without_the_phone_a_request_fails_at_once_and_a_stopped_service_says_so(home, monkeypatch):
    root, paths = home
    with Running(make_gateway(paths)) as running:
        helper, _, _ = registered(root, paths, running)
        started = time.monotonic()
        sock, reply = through_link('com.rungic.calls.v1')
        sock.close()
        assert reply['ok'] is False and reply['error']['code'] == 'unavailable'
        assert 'not connected' in reply['error']['message'] and time.monotonic() - started < 1.0
        monkeypatch.setitem(PORTS, 'com.rungic.calls.v1', free_port())
        helper.control()
        sock, reply = through_link('com.rungic.calls.v1')
        sock.close()
        assert reply['error']['code'] == 'unavailable' and 'not_running' in reply['error']['message']
        # a name outside the four never reaches the helper
        asked = len(helper.streams)
        sock, reply = through_link('com.android.adbd')
        sock.close()
        assert reply['error']['code'] == 'invalid' and len(helper.streams) == asked
        assert all(s['open'] in phone_link.SERVICES for s in helper.streams)


def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


# covers: desktop.rungic-link-gateway-mode/E3
def test_a_new_control_connection_replaces_the_old_and_an_open_stream_goes_on(home, monkeypatch):
    root, paths = home
    echo = socket.create_server(('127.0.0.1', 0))

    def serve():
        conn, _ = echo.accept()
        with conn:
            while data := conn.recv(4096):
                conn.sendall(data)
    threading.Thread(target=serve, daemon=True).start()
    monkeypatch.setitem(PORTS, 'com.rungic.calls.v1', echo.getsockname()[1])
    try:
        with Running(make_gateway(paths)) as running:
            helper, _, _ = registered(root, paths, running)
            first, _ = helper.control()
            # the echo does no token handshake: only bytes go both ways
            stream, reply = through_link('com.rungic.calls.v1')
            assert reply == {'ok': True}
            stream.sendall(b'before')
            assert stream.recv(64) == b'before'
            second, _ = helper.control(via='usb')
            assert wait_for(lambda: {'closed': True} in helper.events)      # the old one was closed
            assert running.gateway.phone.status()['via'] == 'usb'
            stream.sendall(b'after')
            assert stream.recv(64) == b'after'                              # the call audio would go on
            stream.close()
    finally:
        echo.close()


# covers: desktop.rungic-link-gateway-mode/E3
def test_a_silent_control_connection_is_dropped_and_link_hears_it(home):
    root, paths = home
    gateway = make_gateway(paths, phone_link=lambda g: phone_link.PhoneLink(
        g, os.environ['RUNGIC_PHONE_LINK'], os.environ['RUNGIC_SERVICES_LINK'], os.environ['RUNGIC_SERVICES_TOKEN_FILE'],
        ping_after=0.2, dead_after=0.6))
    with Running(gateway) as running:
        helper, _, _ = registered(root, paths, running)
        line = helper.connect(phone_link.ALPN_PHONE)                        # hello, then no pong ever
        line.send({'id': 1, 'op': 'hello', 'name': 'X70', 'via': 'wifi', 'tokenHash': None})
        assert line.receive()['ok']
        assert wait_for(lambda: running.gateway.phone.status()['state'] == 'up')
        frames = []
        try:
            while True:
                frames.append(line.receive())
        except (ConnectionError, OSError):
            pass
        assert {'op': 'ping'} in frames
        assert wait_for(lambda: running.gateway.phone.status()['state'] == 'down')


# ---------------------------------------------------------------------------------------------------- with Link

def confirm_on(helper, line, accept=True, grants=None, request_id=11, skip=0):
    """The helper's 一致 / 不一致 for the next confirm event after `skip` earlier ones (a thread's target)."""
    def answer():
        assert wait_for(lambda: len([e for e in helper.events if e.get('event') == 'confirm']) > skip)
        event = [e for e in helper.events if e.get('event') == 'confirm'][skip]
        line.send({'id': request_id, 'op': 'link.confirm', 'request': event['request'], 'accept': accept,
                   **({'grants': grants} if grants is not None else {})})
    thread = threading.Thread(target=answer, daemon=True)
    thread.start()
    return thread


def events_of(helper, kind):
    return [e for e in helper.events if e.get('event') == kind]


# covers: desktop.rungic-link-gateway-mode/E4
def test_link_pairs_any_time_and_the_phone_shows_the_digits(home):
    """Pairing is always open while the helper is connected (2026-12-23); nothing pairs without 一致 on the
    phone; the hello names the gateway's host (the gateway itself is called what the phone is)."""
    root, paths = home
    with Running(make_gateway(paths)) as running:
        helper, _, _ = registered(root, paths, running)
        line, hello = helper.control(dial=0)
        assert hello['host'] == socket.gethostname() and hello['name'] == 'X70'
        assert hello['pairing'] == {'state': 'open'}
        computer = Client(root / 'computer')
        info = computer.info(running.where)
        assert info['pairing'] is True and info['name'] == 'X70'
        before = time.time() * 1000
        confirm_on(helper, line, grants=['sms', 'calls'])
        paired = computer.pair(running.where, 'host-a', confirm=lambda code, info: True)
        shown, = events_of(helper, 'confirm')
        assert paired['code'] == shown['code'] and paired['grants'] == ['sms', 'calls']
        assert shown['name'] == 'host-a' and shown['grants'] == ['sms', 'calls', 'android']
        assert before + 55_000 <= shown['expires'] <= time.time() * 1000 + 60_000     # 60 s to say 一致
        assert wait_for(lambda: events_of(helper, 'paired'))
        # an older helper's 配对新设备 page still asks for link.pair / link.pair.stop: harmless
        assert helper.request('link.pair')['pairing'] == {'state': 'open'}
        assert helper.request('link.pair.stop')['ok']
        assert helper.request('link.confirm', request=shown['request'], accept=True)['error']['code'] == 'invalid'
        status = helper.request('link.status')
        assert status['host'] == socket.gethostname() and status['pairing'] is True

        connection, hello = computer.control(running.where)
        assert hello['phoneLink']['state'] == 'up' and hello['phoneLink']['via'] == 'wifi'
        peers = helper.request('link.peers')['peers']
        assert [(p['name'], p['online']) for p in peers] == [('host-a', True)] and 'cert' not in peers[0]

        line.close()                                                          # the phone goes away
        event = connection.receive()
        while event.get('event') != 'phone.link':
            event = connection.receive()
        assert event['state'] == 'down'
        connection.close()
        assert wait_for(lambda: running.gateway.phone.control is None)
        with pytest.raises(LinkFailure) as refused:                           # nobody to say 一致: refused at once
            Client(root / 'other').pair(running.where, 'host-b', confirm=lambda code, info: True)
        assert refused.value.code == 'unavailable'
        assert Client(root / 'other').info(running.where)['pairing'] is False


# covers: desktop.rungic-link-gateway-mode/E4
def test_three_refusals_in_a_row_pause_pairing_until_the_phone_resumes_it(home):
    root, paths = home
    gateway = make_gateway(paths, pair_timeout=1.5)
    with Running(gateway) as running:
        helper, _, _ = registered(root, paths, running)
        line, _ = helper.control(dial=0)
        computer = Client(root / 'computer')
        confirm_on(helper, line, accept=False, skip=0)                        # 不一致
        with pytest.raises(LinkFailure) as refused:
            computer.pair(running.where, 'host-a', confirm=lambda code, info: True)
        assert refused.value.code == 'rejected'
        started = time.monotonic()                                            # no answer: the 1.5 s run out
        with pytest.raises(LinkFailure) as refused:
            computer.pair(running.where, 'host-a', confirm=lambda code, info: True)
        assert refused.value.code == 'rejected' and time.monotonic() - started >= 1.4
        assert wait_for(lambda: len(events_of(helper, 'failed')) == 2) and not events_of(helper, 'pairing')
        confirm_on(helper, line, accept=False, skip=2)
        with pytest.raises(LinkFailure):
            computer.pair(running.where, 'host-a', confirm=lambda code, info: True)
        assert wait_for(lambda: events_of(helper, 'pairing'))
        paused, = events_of(helper, 'pairing')
        assert paused['state'] == 'paused' and paused['until'] >= time.time() * 1000 + 590_000      # 10 min
        with pytest.raises(LinkFailure) as refused:                           # Link: “10 分钟后再试”
            computer.pair(running.where, 'host-a', confirm=lambda code, info: True)
        assert refused.value.code == 'busy' and refused.value.message.startswith('too many failed pairings')
        assert len(events_of(helper, 'confirm')) == 3                         # the paused one never reached the phone
        assert helper.request('link.pair.resume')['pairing'] == {'state': 'open'}
        assert wait_for(lambda: len(events_of(helper, 'pairing')) == 2 and events_of(helper, 'pairing')[1]['state'] == 'open')
        confirm_on(helper, line, grants=['sms', 'calls'], skip=3)
        assert computer.pair(running.where, 'host-a', confirm=lambda code, info: True)['grants'] == ['sms', 'calls']


# covers: desktop.rungic-link-gateway-mode/E4
def test_a_computer_that_gives_up_closes_the_phones_page_and_the_next_one_pairs(home):
    """Seen 2026-12-23: Link gave up while the phone showed the digits; the page stayed open and the next
    computer heard “another computer is pairing” until the 60 s ran out."""
    root, paths = home
    with Running(make_gateway(paths)) as running:
        helper, _, _ = registered(root, paths, running)
        line, _ = helper.control(dial=0)
        computer = Client(root / 'computer')
        connection = computer.connect(running.where, protocol.ALPN_PAIR, certificate=False)
        n_m = os.urandom(32)
        connection.send({'id': 2, 'op': 'pair.begin', 'name': 'host-a', 'platform': 'linux',
                         'cert': base64.b64encode(computer.identity.der).decode(), 'commit': pairing.commitment(n_m)})
        assert connection.receive()['ok']
        connection.send({'id': 3, 'op': 'pair.reveal', 'nonce': n_m.hex()})
        assert connection.receive()['ok']
        connection.send({'id': 4, 'op': 'pair.confirm'})
        assert wait_for(lambda: events_of(helper, 'confirm'))
        started = time.monotonic()
        connection.close()
        assert wait_for(lambda: events_of(helper, 'failed'), 5) and time.monotonic() - started < 5
        shown, = events_of(helper, 'confirm')
        failed, = events_of(helper, 'failed')
        assert (failed['computerId'], failed['request'], failed['reason']) == (shown['computerId'], shown['request'], 'left')
        assert helper.request('link.confirm', request=shown['request'], accept=True)['error']['code'] == 'invalid'
        confirm_on(helper, line, grants=['sms'], skip=1)
        assert Client(root / 'next').pair(running.where, 'host-b', confirm=lambda code, info: True)['grants'] == ['sms']


def begin_pairing(computer, where, name='host-a'):
    """pair.begin and pair.reveal on a connection left open (docs/123 §4)."""
    connection = computer.connect(where, protocol.ALPN_PAIR, certificate=False)
    n_m = os.urandom(32)
    connection.send({'id': 2, 'op': 'pair.begin', 'name': name, 'platform': 'linux',
                     'cert': base64.b64encode(computer.identity.der).decode(), 'commit': pairing.commitment(n_m)})
    assert connection.receive()['ok']
    connection.send({'id': 3, 'op': 'pair.reveal', 'nonce': n_m.hex()})
    assert connection.receive()['ok']
    return connection


# covers: desktop.rungic-link-gateway-mode/E4
def test_a_newer_attempt_of_the_same_computer_supersedes_on_the_phone_and_is_not_a_failure(home):
    """docs/123 §4's supersede, in 网关模式: the helper hears `failed` with the older request's number and
    reason `superseded`, then the newer request; supersedes do not count toward the pause."""
    root, paths = home
    with Running(make_gateway(paths)) as running:
        helper, _, _ = registered(root, paths, running)
        line, _ = helper.control(dial=0)
        computer = Client(root / 'computer')
        attempts = []
        for n in range(1, 5):                     # the computer starts again three times
            attempts.append(begin_pairing(computer, running.where))
            assert wait_for(lambda: len(events_of(helper, 'confirm')) == n)
            if n > 1:
                assert attempts[-2].receive()['error']['code'] == 'superseded'
        assert wait_for(lambda: len(events_of(helper, 'failed')) == 3)
        shown = events_of(helper, 'confirm')
        assert [(e['request'], e['reason']) for e in events_of(helper, 'failed')] == \
            [(e['request'], 'superseded') for e in shown[:3]]
        assert not events_of(helper, 'pairing') and running.gateway.phone.pair_failures == 0
        confirm_on(helper, line, grants=['sms'], skip=3)
        attempts[-1].send({'id': 4, 'op': 'pair.confirm'})
        assert attempts[-1].receive() == {'id': 4, 'ok': True, 'grants': ['sms']}
        for connection in attempts:
            connection.close()
        assert wait_for(lambda: events_of(helper, 'paired'))
        paired, = events_of(helper, 'paired')
        assert paired['request'] == shown[3]['request'] and 'reason' not in paired


# covers: desktop.rungic-link-gateway-mode/E4
def test_a_pause_ends_by_itself_and_rungic_gateway_pair_answers_before_the_phone(home):
    root, paths = home
    with Running(make_gateway(paths, pair_timeout=0.5, phone_link=lambda g: phone_link.PhoneLink.from_env(g))) as running:
        running.gateway.phone.pair_pause = 1.0
        helper, _, _ = registered(root, paths, running)
        line, _ = helper.control(dial=0)
        computer = Client(root / 'computer')
        for _ in range(3):                                                    # three timeouts
            with pytest.raises(LinkFailure):
                computer.pair(running.where, 'host-a', confirm=lambda code, info: True)
        assert wait_for(lambda: [e['state'] for e in events_of(helper, 'pairing')] == ['paused', 'open'], 5)
        running.gateway.confirmer = pairing.AutoConfirmer(grants=['sms'])    # pairing mode on the control socket
        assert computer.pair(running.where, 'host-a', confirm=lambda code, info: True)['grants'] == ['sms']
        assert len(events_of(helper, 'confirm')) == 3                         # the phone was not asked


# covers: desktop.rungic-link-gateway-mode/E4
def test_certificates_count_only_on_their_own_alpns(home):
    root, paths = home
    with Running(make_gateway(paths)) as running:
        helper, _, _ = registered(root, paths, running)
        line, _ = helper.control(dial=0)
        computer = Client(root / 'computer')
        confirm_on(helper, line)
        computer.pair(running.where, 'host-a', confirm=lambda code, info: True)
        # the phone's certificate on Link's control ALPN, a computer's on the phone's: refused
        connection = helper.connect(protocol.ALPN_CTL)
        assert connection.receive()['error']['code'] == 'not_paired'
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
        context.set_alpn_protocols([phone_link.ALPN_PHONE])
        context.load_cert_chain(computer.identity.cert, computer.identity.key)
        with context.wrap_socket(socket.create_connection(running.where, timeout=5)) as sock:
            assert json.loads(sock.makefile('rb').readline())['error']['code'] == 'not_paired'


# covers: desktop.rungic-link-gateway-mode/E5
def test_forget_phone_cuts_it_off_and_deletes_its_token(home):
    root, paths = home
    with Running(make_gateway(paths)) as running:
        helper, _, _ = registered(root, paths, running)
        helper.control(dial=0)
        assert (root / 'phone/token').exists()
        with socket.socket(socket.AF_UNIX) as sock:
            sock.connect(str(paths.control))
            sock.sendall(protocol.encode({'id': 1, 'op': 'phone.forget'}))
            assert json.loads(sock.makefile('rb').readline())['forgot'] == 'X70'
        assert wait_for(lambda: {'event': 'forgotten'} in helper.events)
        assert not (root / 'phone/token').exists() and not (root / 'phone/phone.json').exists()
        with pytest.raises((ssl.SSLError, ConnectionError, OSError, ValueError)):
            line = helper.connect(phone_link.ALPN_PHONE)                     # its certificate is no anchor now
            line.send({'id': 1, 'op': 'hello', 'name': 'X70', 'via': 'wifi', 'tokenHash': None})
            line.receive()


# ---------------------------------------------------------------------------------------- the gateway on the phone

# covers: desktop.rungic-link-gateway-mode/E6
def test_without_the_variable_the_gateway_has_no_phone_link_and_offers_no_phone_alpn(tmp_path, monkeypatch):
    """The gateway on the phone (its unit, rungic-link.service, sets neither RUNGIC_PHONE_LINK nor
    RUNGIC_SERVICES_LINK): from_settings makes no PhoneLink, phone_link is never imported, a client asking
    for rl-phone/1 negotiates nothing, and pairing is as before."""
    for name in PHONE_VARIABLES:
        monkeypatch.delenv(name, raising=False)
    unit = (ROOT / 'gateway/systemd/rungic-link.service').read_text()
    assert phone_link.ENV not in unit and phone_link.SERVICES_LINK_ENV not in unit
    code = ('import sys; sys.path.insert(0, %r); from rungic_link import gateway; from rungic_link.identity import Paths;'
            'from pathlib import Path; p = Path(%r);'
            'g = gateway.from_settings(Paths(p / "c", p / "s", p / "r"), host="127.0.0.1", port=0, sources=[]);'
            'print(g.phone is None, "rungic_link.phone_link" in sys.modules)') % (str(ROOT / 'gateway'), str(tmp_path))
    env = {k: v for k, v in os.environ.items() if k not in PHONE_VARIABLES}
    out = subprocess.run([sys.executable, '-c', code], capture_output=True, text=True, timeout=60, env=env)
    assert out.stdout.split() == ['True', 'False'], out.stderr

    gateway = Gateway(Paths(tmp_path / 'c', tmp_path / 's', tmp_path / 'r'), Backends(), name='G100', host='127.0.0.1',
                      port=0, sources=[], control=False)
    with Running(gateway) as running:
        # pairing only while the phone's pairing page is open, as before 网关模式
        computer = Client(tmp_path / 'computer')
        assert computer.info(running.where)['pairing'] is False
        with pytest.raises(LinkFailure) as refused:
            computer.pair(running.where, 'host-a', confirm=lambda code, info: True)
        assert refused.value.code == 'not_pairing'
        gateway.confirmer = pairing.AutoConfirmer(grants=['sms'])
        assert computer.info(running.where)['pairing'] is True
        assert computer.pair(running.where, 'host-a', confirm=lambda code, info: True)['grants'] == ['sms']
        assert gateway.pair_timeout == pairing.TIMEOUT_S
        for alpn in protocol.ALPNS:
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
            context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
            context.set_alpn_protocols([alpn])
            with context.wrap_socket(socket.create_connection(running.where, timeout=5)) as sock:
                assert sock.selected_alpn_protocol() == alpn
        for alpn in phone_link.ALPNS:
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
            context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
            context.set_alpn_protocols([alpn])
            with context.wrap_socket(socket.create_connection(running.where, timeout=5)) as sock:
                assert sock.selected_alpn_protocol() is None
                assert json.loads(sock.makefile('rb').readline())['error']['message'] == 'no supported ALPN protocol'
