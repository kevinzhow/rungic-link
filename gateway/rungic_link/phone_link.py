# SPDX-License-Identifier: MIT
"""网关模式 (docs/123 §10): the phone without root dials out to this gateway, which runs on another Linux host.

Loaded only when RUNGIC_PHONE_LINK names the phone's folder (gateway.from_settings): the gateway on the
phone never imports this module and offers none of its ALPNs. The phone's side of these ALPNs (the
Rungic helper app) is specified in Rungic's gateway-mode design (Rungic docs/129).

  rl-phone-pair/1  登记: Link's commit-reveal and six digits (pairing.py) with the label
                   rungic-link-phone-v1, confirmed on both sides: the helper, and `rungic-gateway
                   pair-phone` here (the control socket's phone.register)
  rl-phone/1       the phone's one control connection: hello, the services token, ping/pong, `streams`
                   asks, the helper's link.* requests (its 配对连接 list), and every computer's pairing
                   (rl-pair/1) for 一致 / 不一致 on the phone: pairing is always open while it is connected.
                   `paired` / `failed` name the request's number, and `failed` says why (pairing.ENDINGS),
                   as on the control socket
  rl-phone-data/1  one stream to one of the phone's four services on its 127.0.0.1; the helper keeps two
                   idle ones dialled

RUNGIC_SERVICES_LINK is a unix socket in the gateway's runtime folder. rungic_services.connect sends
{"service": name} there; this takes an idle data connection, has the helper connect that service, answers
ok and from then on passes bytes: the token's handshake (Rungic docs/126 §3) runs between rungic_services
and the service on the phone, end to end. The helper never sees its proofs.

RUNGIC_PHONE_CONFIRM=<folder> instead of RUNGIC_PHONE_LINK (docs/123 §10a) is for the gateway on the phone
itself: the helper beside it is only the Confirmer and the 配对连接 list. No rl-phone-data/1, no services
socket, no token, and Link hears nothing of it (no phoneLink): the services are this gateway's own local
backends, helper or not. 登记 is confirmed by whoever holds pairing mode on the control socket (the phone's
连接电脑 page), so by touch.

Several phones on one host are several instances of this gateway, one phone each. RUNGIC_USER_RUNTIME_DIR
(set by `rungic-gateway serve`) is where their control sockets are: `phones` asks them for the list in
rl-pair/1's `info` (docs/123 §4).

phone.json (0600, in RUNGIC_PHONE_LINK): the one registered phone, with its certificate. The TLS
context trusts it next to the paired computers, but it is accepted only on these ALPNs, and a computer's
certificate only on Link's. The services token the helper hands over (only when its SHA-256 differs from
the file's) goes into RUNGIC_SERVICES_TOKEN_FILE (0600) and never into a log.
"""
import asyncio
import base64
import binascii
import hashlib
import hmac
import json
import logging
import os
import re
import secrets
import socket
import ssl
import struct
import time
from dataclasses import dataclass, field
from pathlib import Path

from . import pairing
from .identity import cert_id, check_certificate, now_ms, private_dir, write_private_json
from .protocol import FramingError, LinkError, encode, error, error_line, ok, read_frame

log = logging.getLogger('rungic-link')

ENV = 'RUNGIC_PHONE_LINK'
CONFIRM_ENV = 'RUNGIC_PHONE_CONFIRM'
HELPER_NAME = 'Rungic 助手'      # what the phone's pairing page calls the helper that registers (confirm only)
SERVICES_LINK_ENV = 'RUNGIC_SERVICES_LINK'          # rungic_services.LINK_ENV
TOKEN_FILE_ENV = 'RUNGIC_SERVICES_TOKEN_FILE'       # rungic_services.TOKEN_FILE_ENV
ALPN_REGISTER = 'rl-phone-pair/1'
ALPN_PHONE = 'rl-phone/1'
ALPN_DATA = 'rl-phone-data/1'
ALPNS = (ALPN_REGISTER, ALPN_PHONE, ALPN_DATA)
LABEL = b'rungic-link-phone-v1'
# The phone's 本机服务 by name (rungic_services.PORTS): the helper connects these and nothing else.
SERVICES = ('com.rungic.calls.v1', 'com.rungic.device.v1', 'com.rungic.clipboard.v1', 'scrcpy_72756e67')
VIA = ('wifi', 'usb', 'local')         # local: the helper on this phone (confirm only)
TOKEN = re.compile(r'[A-Za-z0-9_=-]{16,256}')
REGISTER_WAIT_S = 300            # `install` and `pair-phone` wait this long for the phone
PING_AFTER_S, DEAD_AFTER_S = 15.0, 45.0
OPEN_WAIT_S, STREAM_WAIT_S = 3.0, 5.0
IDLE_WANTED = 2
# A computer's pairing waits this long for 一致 on the phone; PAIR_FAILS 不一致 / timeouts in a row pause
# pairing for PAIR_PAUSE_S (docs/123 §10: Link says “10 分钟后再试” for `busy` “too many …”).
PAIR_WAIT_S, PAIR_FAILS, PAIR_PAUSE_S = float(pairing.TIMEOUT_S), 3, 600.0
REGISTER_S = 120.0           # 登记: both sides' answers, from register.begin (the helper waits as long)
# The other gateways on this host: rungic-gateway's folders in the user's runtime folder (Instance.runtime).
RUNTIME_ENV = 'RUNGIC_USER_RUNTIME_DIR'
SIBLINGS = 'rungic-gateway-*/rungic-link.sock'
SIBLING_WAIT_S = 0.5             # all asked at once: `info` waits no longer than this for a hung one
CONTROL_OPS = ('phone.status', 'phone.register', 'phone.answer', 'phone.forget')


class PhoneError(Exception):
    """A refused request on these ALPNs or the control socket: an error code and a message."""

    def __init__(self, code, message='', **fields):
        super().__init__(message or code)
        self.code, self.message, self.fields = code, message or code, fields

    def answer(self, request_id):
        return {'id': request_id, 'ok': False, 'error': {'code': self.code, 'message': self.message, **self.fields}}


def register_code(gateway_id, phone_id, n_g, n_h):
    """The six digits of 登记: Link's formula (pairing.pair_code) with LABEL. Ids are the 32-byte digests,
    nonces 32 raw bytes."""
    return pairing.pair_code(gateway_id, phone_id, n_g, n_h, label=LABEL)


def accepted(decision):
    """The pair-phone prompt said y (not N, not cancelled, not failed: a broken prompt never registers)."""
    return decision.done() and not decision.cancelled() and decision.exception() is None and decision.result() is True


def token_hash(value):
    return hashlib.sha256(value).hexdigest()


def via_of(source):
    """How a connection came: from the host's own loopback it is the cable (adb reverse), else the network."""
    return 'usb' if source in ('127.0.0.1', '::1') else 'wifi'


def printable(value, longest, what, required=True):
    if value is None and not required:
        return None
    if not isinstance(value, str) or not value.strip() or len(value) > longest:
        raise PhoneError('invalid', f'{what} must be 1 to {longest} characters')
    return ''.join(c for c in value.strip() if c.isprintable())


async def sibling_phone(control):
    """Another gateway's entry in `phones`, from phone.status on its control socket; None when it has no phone
    or gives no proper answer within SIBLING_WAIT_S."""
    writer = None

    async def ask():
        nonlocal writer
        reader, writer = await asyncio.open_unix_connection(str(control))
        writer.write(encode({'id': 1, 'op': 'phone.status'}))
        await writer.drain()
        return json.loads(await reader.readline())
    try:
        state = await asyncio.wait_for(ask(), SIBLING_WAIT_S)
        if not state.get('phone'):
            return None
        return {'name': str(state['name']), 'phoneId': str(state['gatewayId']), 'port': int(state['port']),
                'connected': state['link']['state'] == 'up', 'pairing': state.get('pairing') is True}
    except (asyncio.TimeoutError, OSError, ValueError, KeyError, TypeError, AttributeError) as e:
        log.debug('no phone from %s: %s', control, e.__class__.__name__)
        return None
    finally:
        if writer is not None:
            writer.close()


class PhoneStore:
    """phone.json: id, name, model, cert (base64 DER), registeredAt, lastSeen, lastPath, via."""

    def __init__(self, path):
        self.path = Path(path)
        self.phone = None
        self.load()

    def load(self):
        try:
            data = json.loads(self.path.read_text())
        except FileNotFoundError:
            data = None
        except ValueError:
            log.warning('%s is not JSON: no phone registered', self.path)
            data = None
        self.phone = data if isinstance(data, dict) and data.get('id') and self.usable(data.get('cert')) else None
        if self.path.exists():
            os.chmod(self.path, 0o600)

    @staticmethod
    def usable(cert):
        """The TLS context trusts this certificate: one that does not load would end every connection."""
        try:
            check_certificate(base64.b64decode(cert or '', validate=True))
        except (binascii.Error, TypeError, ValueError):
            return False
        return True

    def save(self, phone):
        write_private_json(self.path, phone)
        self.phone = phone

    def touch(self, source, via):
        if self.phone:
            self.phone.update(lastSeen=now_ms(), lastPath=source, via=via)
            write_private_json(self.path, self.phone)

    def remove(self):
        found, self.phone = self.phone, None
        self.path.unlink(missing_ok=True)
        return found

    def der(self):
        return base64.b64decode(self.phone['cert']) if self.phone else None


class Registrar:
    """The `rungic-gateway pair-phone` prompt on the control socket: each 登记 goes to it as the event
    phone.request; its y/N comes back as phone.answer. Its going away is N."""

    def __init__(self, write):
        self.write, self.pending, self.counter = write, {}, 0

    async def confirm(self, request):
        self.counter += 1
        number_ = self.counter
        future = asyncio.get_running_loop().create_future()
        self.pending[number_] = future
        try:
            await self.write({'event': 'phone.request', 'request': number_, **request})
            return await future
        except (ConnectionError, OSError):
            return False
        finally:
            self.pending.pop(number_, None)

    def answer(self, number_, accept):
        future = self.pending.get(number_)
        if future is not None and not future.done():
            future.set_result(accept is True)

    def finished(self, request, registered, reason=None):
        async def tell():
            try:
                await self.write({'event': 'phone.registered' if registered else 'phone.failed',
                                  'name': request['name'], **({'reason': reason} if reason else {})})
            except (ConnectionError, OSError):
                pass
        asyncio.ensure_future(tell())

    def close(self):
        for future in list(self.pending.values()):
            if not future.done():
                future.set_result(False)


class PageRegistrar:
    """Confirm only: 登记 on the phone's own pairing page. Whoever holds pairing mode on the control socket
    (the 连接电脑 page, `rungic-link pair`) shows the digits as an ordinary request that has nothing to
    allow, and answers it; the page closing is 不一致."""

    ENDINGS = {'timed out': 'timeout', 'the phone went away': 'left'}

    def __init__(self, confirmer):
        self.confirmer, self.shown = confirmer, None

    def confirm(self, request):
        self.shown = pairing.PairingRequest(HELPER_NAME, 'android', request['phoneId'], request['code'], ())
        return self.answered()

    async def answered(self):
        return await self.confirmer.confirm(self.shown) is not None

    def finished(self, request, registered, reason=None):
        self.confirmer.finished(self.shown, registered, None if registered else self.ENDINGS.get(reason, 'rejected'))


class PhoneConfirmer(pairing.Confirmer):
    """The helper as the phone's 一致 / 不一致 for a computer's pairing (docs/123 §10): each request goes to it
    as the event confirm, its answer comes back as link.confirm; its connection ending is 不一致. Request
    numbers count on across the phone's connections, so an answer meant for an old one never lands. As
    ControlConfirmer, `paired` / `failed` name their request, so the helper tells a superseded request's
    `failed` from the newer request of the same computer."""

    def __init__(self, link, write):
        self.link, self.write, self.pending = link, write, {}
        self.timeout = link.pair_wait
        self.numbers = {}            # id(PairingRequest) -> its number, until finished()

    async def confirm(self, request):
        self.link.requests += 1
        number_ = self.link.requests
        self.numbers[id(request)] = number_   # pairing.serve holds the request until finished()
        future = asyncio.get_running_loop().create_future()
        self.pending[number_] = (future, request)
        try:
            await self.write({'event': 'confirm', 'request': number_, 'name': request.name,
                              'platform': request.platform, 'computerId': request.computer_id, 'code': request.code,
                              'grants': list(request.grants),
                              'expires': now_ms() + int(min(self.timeout, self.link.gateway.pair_timeout) * 1000)})
            return await future
        except (ConnectionError, OSError):
            return None
        finally:
            self.pending.pop(number_, None)

    def answer(self, number_, accept, grants):
        """False when that request is not waiting (it ended, or is not this connection's)."""
        future, request = self.pending.get(number_, (None, None))
        if future is None or future.done():
            return False
        chosen = [g for g in request.grants if grants is None or g in grants]
        future.set_result(chosen if accept else None)
        return True

    def finished(self, request, paired, reason=None):
        number_ = self.numbers.pop(id(request), None)
        if reason != 'superseded':       # the same computer started again: not a failure (pairing.serve)
            self.link.pairing_ended(paired)

        async def tell():
            told = {'event': 'paired' if paired else 'failed', 'request': number_, 'name': request.name,
                    'computerId': request.computer_id}
            if not paired and reason:
                told['reason'] = reason
            try:
                await self.write(told)
            except (ConnectionError, OSError):
                pass
        asyncio.ensure_future(tell())

    def close(self):
        for future, _ in list(self.pending.values()):
            if not future.done():
                future.set_result(None)


@dataclass(eq=False)
class DataConn:
    """One rl-phone-data/1 connection: idle in the pool until taken, then one stream."""
    reader: object
    writer: object
    write: object
    first: object = None          # the helper's first line: its answer to `open` (or its end while idle)
    taken: object = None
    finished: object = None
    since: float = field(default_factory=time.monotonic)

    def finish(self, abort=False):
        if not self.finished.done():
            self.finished.set_result(None)
        if abort:
            self.writer.transport.abort()     # an idle one on a path that may be gone: no close_notify wait
        elif not self.writer.is_closing():
            self.writer.close()


class PhoneLink:
    """`services_socket` and `token_file` None: confirm only (the module's RUNGIC_PHONE_CONFIRM)."""

    def __init__(self, gateway, folder, services_socket=None, token_file=None, *, ping_after=PING_AFTER_S,
                 dead_after=DEAD_AFTER_S, register_timeout=REGISTER_S, open_wait=OPEN_WAIT_S,
                 stream_wait=STREAM_WAIT_S, hello_timeout=15.0, pair_wait=PAIR_WAIT_S, pair_pause=PAIR_PAUSE_S,
                 user_runtime=None):
        self.gateway = gateway
        self.user_runtime = Path(user_runtime) if user_runtime else None     # None: no other gateways (confirm only)
        self.confirm_only = services_socket is None
        self.pair_wait = pair_wait
        if not self.confirm_only:       # there the phone's own pairing page keeps its own
            gateway.pair_timeout = min(gateway.pair_timeout, pair_wait)
        self.pair_pause = pair_pause
        self.pair_failures = 0          # 不一致 / timeouts in a row
        self.paused_until = None        # ms: pairing paused until then
        self.pause_timer = None
        self.requests = 0               # PhoneConfirmer's request numbers
        self.host_name = socket.gethostname()
        self.folder = Path(folder)
        self.store = PhoneStore(self.folder / 'phone.json')
        self.services_socket = None if self.confirm_only else Path(services_socket)
        self.token_file = None if self.confirm_only else Path(token_file)
        self.ping_after, self.dead_after = ping_after, dead_after
        self.register_timeout, self.open_wait, self.stream_wait = register_timeout, open_wait, stream_wait
        self.hello_timeout = hello_timeout
        self.lockout = pairing.Lockout()
        self.registrar = None           # the pair-phone prompt while it is open
        self._registering = False       # one 登记 at a time
        self.control = None             # the current PhoneControl
        self.idle = []                  # DataConn waiting for an `open`
        self.arrived = None             # asyncio.Event: a data connection joined the pool
        self.asked = 0.0
        self.link = {'state': 'down', 'via': None, 'since': None, 'host': None}
        self.server = None

    @property
    def alpns(self):
        return (ALPN_REGISTER, ALPN_PHONE) if self.confirm_only else ALPNS

    @property
    def control_ops(self):
        return () if self.confirm_only else CONTROL_OPS

    @classmethod
    def from_env(cls, gateway, environ=os.environ):
        folder, confirm = environ.get(ENV), environ.get(CONFIRM_ENV)
        if folder and confirm:
            raise RuntimeError(f'{ENV} (the phone is elsewhere) and {CONFIRM_ENV} (this is the phone) exclude each other')
        if confirm:
            return cls(gateway, confirm)
        services = environ.get(SERVICES_LINK_ENV)
        token = environ.get(TOKEN_FILE_ENV)
        if not (folder and services and token):
            raise RuntimeError(f'网关模式 needs {ENV}, {SERVICES_LINK_ENV} and {TOKEN_FILE_ENV} (rungic-gateway serve sets them)')
        return cls(gateway, folder, services, token, user_runtime=environ.get(RUNTIME_ENV))

    # ---- the gateway's side ------------------------------------------------------------------
    def trust(self):
        der = self.store.der()
        return ((cert_id(der),), der) if der else ((), b'')

    def status(self):
        """phoneLink of hello and device.status (docs/123 §10); None (left out) when confirm only: Link would
        take `down` for a phone out of reach."""
        return None if self.confirm_only else dict(self.link)

    async def phones(self):
        """`phones` of rl-pair/1's info (docs/123 §4): the phone of each gateway running on this host, by
        port, this one's included; None (left out) unless another gateway here has a phone. Asked afresh
        each time: a gateway that is stopped, dead or hung is simply not in it."""
        if self.user_runtime is None:
            return None
        others = [path for path in self.user_runtime.glob(SIBLINGS) if path != self.gateway.paths.control]
        found = [p for p in await asyncio.gather(*map(sibling_phone, others)) if p is not None]
        if not found:
            return None
        if self.store.phone:
            found.append({'name': self.gateway.name, 'phoneId': self.gateway.phone_id, 'port': self.gateway.port,
                          'connected': self.link['state'] == 'up', 'pairing': self.pairing_open()})
        return sorted(found, key=lambda p: p['port'])

    def set_link(self, state, via=None, host=None):
        self.link = {'state': state, 'via': via, 'since': now_ms(), 'host': host}
        log.info('phone link %s%s', state, f' via {via} from {host}' if via else '')
        if not self.confirm_only:
            self.gateway.broadcast({'event': 'phone.link', **self.link})

    async def start(self):
        self.arrived = asyncio.Event()
        private_dir(self.folder)
        if self.confirm_only:
            log.info('pairing on this phone: %s', 'by the helper while it is connected' if self.store.phone else
                     'no helper registered yet, on the pairing page')
            return
        path = self.services_socket
        path.parent.mkdir(parents=True, exist_ok=True)
        path.unlink(missing_ok=True)
        old = os.umask(0o077)
        try:
            self.server = await asyncio.start_unix_server(self.services_client, str(path))
        finally:
            os.umask(old)
        os.chmod(path, 0o600)
        phone = self.store.phone
        log.info('网关模式: %s; services through %s', f'phone {phone["name"]} ({phone["id"][:16]})' if phone else
                 'no phone registered yet', path)

    async def close(self):
        if self.pause_timer is not None:
            self.pause_timer.cancel()
        if self.server:
            self.server.close()
            self.services_socket.unlink(missing_ok=True)
        if self.control:
            self.control.close()
        self.drop_idle()

    async def serve(self, alpn, reader, writer, write, der, source):
        if alpn == ALPN_REGISTER:
            await self.register(reader, write, source)
            return
        phone = self.store.phone
        if not phone or not der or not hmac.compare_digest(cert_id(der), phone['id']):
            await write(error_line('not_paired', 'this phone is not registered with this gateway'))
            return
        if alpn == ALPN_PHONE:
            await PhoneControl(self, reader, write, source).run()
        else:
            await self.serve_data(reader, writer, write)

    # ---- 登记 (rl-phone-pair/1) ----------------------------------------------------------------
    def current_registrar(self):
        """Who confirms a 登记 now; None: nobody is waiting for one."""
        if not self.confirm_only:
            return self.registrar
        return PageRegistrar(self.gateway.confirmer) if self.gateway.confirmer is not None else None

    async def register(self, reader, write, source):
        loop = asyncio.get_running_loop()
        state = {}
        decision = frame_task = None
        deadline = loop.time() + self.register_timeout
        claimed = shown = succeeded = False
        page = None                   # confirm only: the pairing page's claim, one request on it at a time
        reason = None
        try:
            while True:
                if frame_task is None:
                    frame_task = asyncio.ensure_future(read_frame(reader))
                waits = {frame_task} | ({decision} if decision is not None and not decision.done() else set())
                done, _ = await asyncio.wait(waits, timeout=max(0.0, deadline - loop.time()),
                                             return_when=asyncio.FIRST_COMPLETED)
                if not done and not state:
                    return
                if not done or (decision in done and not accepted(decision)):
                    reason = 'timed out' if not done else 'declined on the gateway'
                    await write({'ok': False, 'error': {'code': 'declined', 'message': reason}})
                    return
                if frame_task not in done:
                    continue          # the prompt here said y first: wait for the helper's register.confirm
                task, frame_task = frame_task, None
                try:
                    frame = task.result()
                except FramingError as e:
                    await write(error(None, 'invalid', str(e)))
                    if e.fatal:
                        return
                    continue
                if frame is None:
                    reason = 'the phone went away'
                    return
                request_id = frame.get('id') if isinstance(frame.get('id'), int) and not isinstance(frame.get('id'), bool) else None
                op = frame.get('op')
                try:
                    if request_id is None or not isinstance(op, str):
                        raise PhoneError('invalid', 'a request needs an integer id and an op')
                    if op == 'info':
                        phone = self.store.phone
                        await write(ok(request_id, v=1, product='rungic-gateway', name=self.gateway.name,
                                       host=self.host_name, gatewayId=self.gateway.phone_id,
                                       role='confirm' if self.confirm_only else 'gateway',
                                       registering=self.current_registrar() is not None,
                                       phone=phone['name'] if phone else None))
                    elif op == 'register.begin':
                        if state:
                            raise PhoneError('invalid', '登记 already begun on this connection')
                        registrar = self.current_registrar()
                        if registrar is None:
                            raise PhoneError('not_pairing', "the phone's pairing page is not open" if self.confirm_only else
                                             'the gateway is not waiting for a phone (rungic-gateway pair-phone)')
                        left = self.lockout.remaining(source)
                        if left:
                            raise PhoneError('busy', f'too many failed attempts; try again in {int(left // 60) + 1} min')
                        name = printable(frame.get('name'), 64, 'name')
                        model = printable(frame.get('model'), 128, 'model', required=False)
                        try:
                            der = base64.b64decode(frame.get('cert') or '', validate=True)
                            check_certificate(der)
                        except (binascii.Error, TypeError, ValueError) as e:
                            raise PhoneError('invalid', f'cert: {e}') from None
                        commit = frame.get('commit')
                        try:
                            pairing.hex32(commit, 'commit')
                        except LinkError as e:
                            raise PhoneError('invalid', e.message) from None
                        phone = self.store.phone
                        # Confirm only: a reinstalled helper replaces the old one, the person confirming is enough.
                        if phone and phone['id'] != cert_id(der) and not self.confirm_only:
                            raise PhoneError('has_phone', f'this gateway already has {phone["name"]}', phone=phone['name'])
                        if self._registering:
                            raise PhoneError('busy', 'another phone is registering')
                        if self.confirm_only:
                            page = self.gateway.pairing_claim(f'helper {cert_id(der)}', lambda: None)
                            if page is None:
                                raise PhoneError('busy', 'a computer is pairing')
                        self._registering = claimed = True
                        n_g = secrets.token_bytes(32)
                        state.update(name=name, model=model, der=der, commit=commit.lower(), n_g=n_g, registrar=registrar)
                        deadline = loop.time() + self.register_timeout
                        await write(ok(request_id, nonce=n_g.hex()))
                    elif op == 'register.reveal':
                        if not state or 'code' in state:
                            raise PhoneError('invalid', 'register.reveal comes once, after register.begin')
                        try:
                            n_h = pairing.hex32(frame.get('nonce'), 'nonce')
                        except LinkError as e:
                            raise PhoneError('invalid', e.message) from None
                        if not hmac.compare_digest(pairing.commitment(n_h), state['commit']):
                            self.lockout.fail(source)
                            await write(PhoneError('bad_commit', 'the nonce does not match the commitment').answer(request_id))
                            return
                        phone_id = cert_id(state['der'])
                        state['code'] = register_code(bytes.fromhex(self.gateway.phone_id), bytes.fromhex(phone_id),
                                                      state['n_g'], n_h)
                        state['request'] = {'name': state['name'], 'model': state['model'], 'phoneId': phone_id,
                                            'code': state['code'], 'source': source, 'via': via_of(source)}
                        decision = asyncio.ensure_future(state['registrar'].confirm(state['request']))
                        shown = True
                        await write(ok(request_id))
                    elif op == 'register.confirm':
                        if decision is None:
                            raise PhoneError('invalid', 'register.confirm comes after register.reveal')
                        try:
                            await asyncio.wait_for(asyncio.shield(decision), max(0.0, deadline - loop.time()))
                        except Exception:
                            pass
                        if not accepted(decision):
                            reason = 'not confirmed on the gateway' if decision.done() else 'timed out'
                            await write(PhoneError('declined', reason).answer(request_id))
                            return
                        self.registered(state['der'], state['name'], state['model'], source)
                        succeeded = True
                        self.lockout.succeed(source)
                        await write(ok(request_id, name=self.gateway.name))
                        return
                    else:
                        raise PhoneError('invalid', f'{op} is not an rl-phone-pair/1 request')
                except PhoneError as e:
                    await write(e.answer(request_id))
        finally:
            for task in (frame_task, decision):
                if task is not None and not task.done():
                    task.cancel()
            if shown and not succeeded:
                self.lockout.fail(source)
            if shown:
                state['registrar'].finished(state['request'], succeeded, reason)
            if claimed:
                self._registering = False
            if page is not None:
                self.gateway.pairing_release(page)

    def registered(self, der, name, model, source):
        phone = {'id': cert_id(der), 'name': name, 'model': model, 'cert': base64.b64encode(der).decode(),
                 'registeredAt': now_ms(), 'lastSeen': None, 'lastPath': source, 'via': via_of(source)}
        before = self.store.phone
        self.store.save(phone)
        if self.confirm_only:                   # the gateway keeps its own name
            if self.control and before and before['id'] != phone['id']:
                self.control.forgotten()
            self.gateway.action({'name': name, 'id': phone['id']}, 'phone.register')
            log.info('registered the helper %s (%s): it shows pairing requests from now on', name, phone['id'][:16])
            return
        settings = self.gateway.paths.settings
        try:
            values = json.loads(settings.read_text())
        except (OSError, ValueError):
            values = {}
        if not values.get('name'):
            # the gateway is called what the phone is called (Link shows this name)
            values['name'] = self.gateway.name = name
            write_private_json(settings, values)
        self.gateway.action({'name': name, 'id': phone['id']}, 'phone.register', via=phone['via'])
        log.info('registered phone %s (%s) from %s', name, phone['id'][:16], source)

    def forget(self, by):
        """The phone is no longer registered: its connections end, its token is deleted."""
        phone = self.store.remove()
        if self.token_file is not None:
            self.token_file.unlink(missing_ok=True)
        if self.control:
            self.control.forgotten()
        self.drop_idle()
        if phone:
            self.gateway.action({'name': phone['name'], 'id': phone['id']}, 'phone.forget', by=by)
            log.info('forgot phone %s (%s), by %s', phone['name'], phone['id'][:16], by)
        return phone

    # ---- a computer's pairing: always open while the phone is connected (docs/123 §10) ----------
    def pairing_state(self):
        return {'state': 'paused', 'until': self.paused_until} if self.paused_until else {'state': 'open'}

    def pairing_open(self):
        return self.control is not None and not self.paused_until

    def pair_confirmer(self):
        """gateway.pair_confirmer without `rungic-gateway pair`: the helper, or the LinkError why not."""
        if self.paused_until:
            left = max(0, self.paused_until - now_ms()) / 1000
            raise LinkError('busy', f'too many failed pairings; try again in {int(left // 60) + 1} min')
        if self.control is None:
            if self.confirm_only:                # as without a helper: the phone's page is the other way
                raise LinkError('not_pairing', "the phone's pairing page is not open")
            raise LinkError('unavailable', 'the phone is not connected to its gateway')
        return self.control.confirmer

    def pairing_ended(self, paired):
        if paired:
            self.pair_failures = 0
            return
        self.pair_failures += 1
        if self.pair_failures >= PAIR_FAILS:
            self.pair_failures = 0
            self.paused_until = now_ms() + int(self.pair_pause * 1000)
            if self.pause_timer is not None:
                self.pause_timer.cancel()
            self.pause_timer = asyncio.get_running_loop().call_later(self.pair_pause, self.resume_pairing)
            log.info('pairing paused for %d min: %d failed pairings in a row', self.pair_pause // 60, PAIR_FAILS)
            self.tell_pairing()

    def resume_pairing(self):
        """The pause ends (its time is up, or link.pair.resume on the phone: then each computer's own count of
        failures, gateway.lockout, starts again too)."""
        if self.pause_timer is not None:
            self.pause_timer.cancel()
            self.pause_timer = None
        if self.paused_until:
            self.paused_until = None
            self.gateway.lockout = pairing.Lockout()
            log.info('pairing open again')
            self.tell_pairing()

    def tell_pairing(self):
        if self.control is not None:
            self.control.spawn(self.control.write({'event': 'pairing', **self.pairing_state()}))

    # ---- the token ---------------------------------------------------------------------------
    def token_matches(self, digest):
        try:
            value = self.token_file.read_bytes().strip()
        except OSError:
            return False
        return isinstance(digest, str) and hmac.compare_digest(token_hash(value), digest.lower())

    def store_token(self, value):
        if not isinstance(value, str) or not TOKEN.fullmatch(value):
            raise PhoneError('invalid', 'not a services token')
        private_dir(self.token_file.parent)
        temp = self.token_file.with_name(f'.{self.token_file.name}.new')
        fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.write(fd, value.encode() + b'\n')
            os.fsync(fd)
        finally:
            os.close(fd)
        os.replace(temp, self.token_file)
        log.info('services token from the phone stored')

    # ---- data connections --------------------------------------------------------------------
    async def serve_data(self, reader, writer, write):
        loop = asyncio.get_running_loop()
        conn = DataConn(reader, writer, write, first=asyncio.ensure_future(read_frame(reader)),
                        taken=loop.create_future(), finished=loop.create_future())
        self.idle.append(conn)
        self.arrived.set()
        try:
            await asyncio.wait({conn.first, conn.taken}, return_when=asyncio.FIRST_COMPLETED)
            if conn.taken.done():
                await conn.finished
        finally:
            if conn in self.idle:
                self.idle.remove(conn)
            if not conn.first.done():
                conn.first.cancel()
            conn.finish()

    def drop_idle(self):
        for conn in list(self.idle):
            conn.finish(abort=True)
        self.idle.clear()

    def ask(self):
        loop = asyncio.get_running_loop()
        if self.control is not None and loop.time() - self.asked >= 1.0:
            self.asked = loop.time()
            self.control.spawn(self.control.write({'event': 'streams', 'want': IDLE_WANTED}))

    async def take(self, deadline):
        loop = asyncio.get_running_loop()
        while True:
            while self.idle:
                conn = self.idle.pop(0)
                if conn.first.done() or conn.writer.is_closing():
                    continue
                conn.taken.set_result(True)
                return conn
            left = deadline - loop.time()
            if left <= 0 or self.control is None:
                raise PhoneError('unavailable', 'the phone is not connected' if self.control is None else
                                 'no stream from the phone in time')
            self.ask()
            self.arrived.clear()
            try:
                await asyncio.wait_for(self.arrived.wait(), left)
            except asyncio.TimeoutError:
                pass

    async def open(self, name):
        """A data connection the helper has connected to the service `name` (PhoneError otherwise)."""
        if name not in SERVICES:
            raise PhoneError('invalid', f'{name!r} is not one of the phone services')
        loop = asyncio.get_running_loop()
        deadline = loop.time() + self.stream_wait
        while True:
            conn = await self.take(deadline)
            try:
                await conn.write({'open': name})
                wait = max(0.05, min(self.open_wait, deadline - loop.time()))
                reply = await asyncio.wait_for(asyncio.shield(conn.first), wait)
            except (asyncio.TimeoutError, ConnectionError, OSError, FramingError, ssl.SSLError,
                    asyncio.IncompleteReadError):
                conn.finish()
                continue
            if isinstance(reply, dict) and reply.get('ok') is True:
                return conn
            conn.finish()
            if reply is None:
                continue
            detail = reply.get('error') if isinstance(reply, dict) else None
            raise PhoneError('unavailable', f'{name}: {detail or "refused"} on the phone')

    async def services_client(self, reader, writer):
        """One rungic_services.connect through RUNGIC_SERVICES_LINK (the gateway's own processes only)."""
        conn = None
        try:
            sock = writer.get_extra_info('socket')
            _, uid, _ = struct.unpack('3i', sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
            if uid != os.getuid():
                return
            line = await asyncio.wait_for(reader.readline(), 5)
            try:
                name = json.loads(line)['service']
            except (ValueError, KeyError, TypeError):
                writer.write(encode({'ok': False, 'error': {'code': 'invalid', 'message': 'expected {"service": name}'}}))
                await writer.drain()
                return
            try:
                conn = await self.open(name)
            except PhoneError as e:
                writer.write(encode({'ok': False, 'error': {'code': e.code, 'message': e.message}}))
                await writer.drain()
                return
            writer.write(encode({'ok': True}))
            await writer.drain()
            from .gateway import relay
            await relay(reader, writer, conn.reader, conn.writer)
        except (ConnectionError, OSError, asyncio.TimeoutError, ssl.SSLError):
            pass
        finally:
            if conn is not None:
                conn.finish()
            if not writer.is_closing():
                writer.close()

    # ---- the control socket (rungic-gateway) -------------------------------------------------
    async def control_op(self, request_id, op, frame, write):
        try:
            if op == 'phone.status':
                phone = self.store.phone
                await write(ok(request_id, phone={k: v for k, v in phone.items() if k != 'cert'} if phone else None,
                               link=self.status(), token=self.token_file.is_file(),
                               registering=self.registrar is not None, idle=len(self.idle),
                               pairing=self.pairing_open(),
                               name=self.gateway.name, gatewayId=self.gateway.phone_id, port=self.gateway.port))
            elif op == 'phone.register':
                if self.registrar is not None and self.registrar.write is not write:
                    raise PhoneError('busy', 'another pair-phone is waiting')
                self.registrar = Registrar(write)
                phone = self.store.phone
                await write(ok(request_id, name=self.gateway.name, gatewayId=self.gateway.phone_id,
                               port=self.gateway.port, phone=phone['name'] if phone else None))
            elif op == 'phone.answer':
                if self.registrar is not None and self.registrar.write is write:
                    self.registrar.answer(frame.get('request'), frame.get('accept') is True)
            elif op == 'phone.forget':
                phone = self.forget(by='gateway')
                await write(ok(request_id, forgot=phone['name'] if phone else None))
        except PhoneError as e:
            await write(e.answer(request_id))

    def control_closed(self, write):
        if self.registrar is not None and self.registrar.write is write:
            self.registrar.close()
            self.registrar = None


class PhoneControl:
    """The phone's rl-phone/1 connection."""

    def __init__(self, link, reader, write, source):
        self.link, self.reader, self.write, self.source = link, reader, write, source
        self.gateway = link.gateway
        self.received = time.monotonic()
        self.tasks = set()
        self.confirmer = PhoneConfirmer(link, write)
        self.closed = False

    async def run(self):
        try:
            frame = await asyncio.wait_for(read_frame(self.reader), self.link.hello_timeout)
        except (asyncio.TimeoutError, FramingError):
            await self.write(error_line('invalid', 'expected hello'))
            return
        if not frame or frame.get('op') != 'hello' or not isinstance(frame.get('id'), int):
            await self.write(error_line('invalid', 'expected hello'))
            return
        via = frame.get('via') if frame.get('via') in VIA else via_of(self.source)
        digest = frame.get('tokenHash')
        send_token = not self.link.confirm_only and isinstance(digest, str) and not self.link.token_matches(digest)
        old, self.link.control = self.link.control, self
        if old is not None:
            log.info('phone control connection from %s replaces the one from %s', self.source, old.source)
            old.close(abort=True)
        self.link.drop_idle()        # dialled on the old path: the helper dials new ones after this hello
        await self.write(ok(frame['id'], name=self.gateway.name, host=self.link.host_name, sendToken=send_token,
                            pairing=self.link.pairing_state()))
        self.link.store.touch(self.source, via)
        self.link.set_link('up', via, self.source)
        heartbeat = asyncio.ensure_future(self.heartbeat())
        try:
            while True:
                try:
                    frame = await read_frame(self.reader)
                except FramingError as e:
                    await self.write(error(None, 'invalid', str(e)))
                    if e.fatal:
                        return
                    self.received = time.monotonic()
                    continue
                if frame is None:
                    return
                self.received = time.monotonic()
                self.dispatch(frame)
        finally:
            heartbeat.cancel()
            for task in list(self.tasks):
                task.cancel()
            self.end()

    def end(self):
        """No longer the phone's control connection (once): Link hears phone.link down at once."""
        self.confirmer.close()
        if self.link.control is self:
            self.link.control = None
            self.link.set_link('down')

    def close(self, abort=False):
        """abort: a dead or replaced path; TLS's close would wait for the peer's close_notify (30 s)."""
        self.closed = True
        self.end()
        transport = getattr(self.write.writer, 'transport', None)
        if abort and transport is not None:
            transport.abort()
        else:
            self.write.close()

    def forgotten(self):
        async def tell():
            try:
                await self.write({'event': 'forgotten'})
            finally:
                self.close()
        self.spawn(tell())

    async def heartbeat(self):
        pinged = 0.0
        while True:
            await asyncio.sleep(min(1.0, self.link.ping_after / 4))
            idle = time.monotonic() - self.received
            if idle >= self.link.dead_after:
                log.info('phone control connection: no data for %d s, closing', idle)
                self.close(abort=True)
                return
            if idle >= self.link.ping_after and pinged < self.received:
                pinged = time.monotonic()
                self.spawn(self.write({'op': 'ping'}))

    def spawn(self, coroutine):
        task = asyncio.ensure_future(coroutine)
        self.tasks.add(task)
        task.add_done_callback(self.done)

    def done(self, task):
        self.tasks.discard(task)
        if not task.cancelled() and isinstance(task.exception(), (ConnectionError, OSError)):
            self.close()

    def dispatch(self, frame):
        if 'id' not in frame and frame.get('op') == 'ping':
            self.spawn(self.write({'op': 'pong'}))
            return
        if 'id' not in frame and frame.get('op') == 'pong':
            return
        request_id = frame.get('id')
        if not isinstance(request_id, int) or isinstance(request_id, bool) or not isinstance(frame.get('op'), str):
            self.spawn(self.write(error(None, 'invalid', 'a request needs an integer id and an op')))
            return
        self.spawn(self.respond(request_id, frame['op'], frame))

    async def respond(self, request_id, op, frame):
        gateway = self.gateway
        try:
            if op == 'token' and not self.link.confirm_only:
                self.link.store_token(frame.get('token'))
                await self.write(ok(request_id))
            elif op == 'link.status':
                await self.write(ok(request_id, name=gateway.name, host=self.link.host_name, gatewayId=gateway.phone_id,
                                    port=gateway.port, pairing=gateway.pairing_open(),
                                    pairingState=self.link.pairing_state(), connected=len(gateway.sessions)))
            elif op == 'link.peers':
                online = {s.peer_id for s in gateway.sessions}
                from .gateway import shown_peer          # never a push registration's tokens and key
                await self.write(ok(request_id, peers=[dict(shown_peer(p), online=p['id'] in online)
                                                       for p in gateway.store.all()]))
            elif op in ('link.pair', 'link.pair.stop'):
                # pairing is always open now: an older helper's 配对新设备 page still asks
                await self.write(ok(request_id, name=gateway.name, port=gateway.port, offered=list(gateway.offered),
                                    pairing=self.link.pairing_state()))
            elif op == 'link.confirm':
                grants = frame.get('grants')
                if not self.confirmer.answer(frame.get('request'), frame.get('accept') is True,
                                             grants if isinstance(grants, list) else None):
                    raise LinkError('invalid', 'that pairing request is not waiting any more')
                await self.write(ok(request_id))
            elif op == 'link.pair.resume':
                self.link.resume_pairing()
                await self.write(ok(request_id, pairing=self.link.pairing_state()))
            elif op == 'link.forget':
                found = gateway.store.find(str(frame.get('peer') or ''))
                if len(found) != 1:
                    raise LinkError('not_found' if not found else 'invalid',
                                    'no paired computer with that id' if not found else 'the id prefix matches several computers')
                gateway.forget(found[0]['id'], by='phone')
                await self.write(ok(request_id, forgot={k: found[0][k] for k in ('id', 'name')}))
            elif op == 'link.grant':
                peer = gateway.grant(str(frame.get('peer') or ''), frame.get('grant'), frame.get('allow') is True)
                await self.write(ok(request_id, peer={k: peer[k] for k in ('id', 'name', 'grants')}))
            elif op == 'phone.leave':
                await self.write(ok(request_id))
                self.link.forget(by='phone')
            else:
                raise LinkError('invalid', f'{op} is not an rl-phone/1 request')
        except LinkError as e:
            await self.write(error(request_id, e.code, e.message))
        except PhoneError as e:
            await self.write(e.answer(request_id))
