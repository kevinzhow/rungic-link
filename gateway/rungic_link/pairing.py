# SPDX-License-Identifier: MIT
"""Numeric-comparison pairing on rl-pair/1 (docs/123 §4).

The computer commits to its nonce (pair.begin: SHA-256(nM)), learns the phone's (nP), then reveals
nM (pair.reveal). Both sides show code = uint32_be(SHA-256("rungic-link-pair-v1" ‖ phoneId ‖ macId ‖
nP ‖ nM)[0..4]) mod 1000000; the phone writes peers.json only after both people confirmed (the phone's
Confirmer and the computer's pair.confirm), within 10 minutes of the digits appearing. Three failures from one source
within 10 minutes pause pairing from that source for 10 minutes.

One pairing at a time: a pair.begin from another computer is told `busy`, but a newer pair.begin
from the computer already pairing (the same certificate) supersedes its older attempt, whose
connection may be dead without the phone knowing: the older one is told `superseded` and closed,
its Confirmer request ends, and it does not count as a failure. A computer that goes away after
pair.reveal (before or after its pair.confirm) ends its request at once.

The phone-side confirmation is a Confirmer: gateway.py's control socket hands it to whoever holds
pairing mode there, the 连接电脑 page of the Agent app's settings (pairing_page.py) or the
`rungic-link pair` command line, without touching this module. In 网关模式 (docs/123 §10) the
phone's helper is the Confirmer whenever it is connected (phone_link.py), and so is the helper on the
phone the gateway itself runs on (§10a); pairing mode on the control socket comes first while it is open.
"""
import asyncio
import base64
import binascii
import hashlib
import hmac
import secrets
import time
from dataclasses import dataclass

from .identity import cert_id, check_certificate
from .protocol import FramingError, LinkError, check_request, error, ok, read_frame

LABEL = b'rungic-link-pair-v1'
# How long the two people have once the digits are up, and how long a connection may take before that.
TIMEOUT_S, IDLE_S = 600, 120
LOCK_FAILURES, LOCK_WINDOW_S, LOCK_PAUSE_S = 3, 600, 600
# Why a pairing the phone showed ended without pairing (Confirmer.finished): the phone said “不一致”;
# nobody confirmed within TIMEOUT_S; the computer went away (its own “不一致”, or its connection
# ended); a newer attempt of the same computer took over.
ENDINGS = ('rejected', 'timeout', 'left', 'superseded')
PLATFORMS = ('macos', 'windows', 'linux', 'android', 'ios', 'other')


def pair_code(phone_id, mac_id, n_p, n_m, label=LABEL):
    """§4 step 5: the six digits both sides show. Ids are the 32-byte digests, nonces 32 raw bytes.
    `label`: Link's pairing keeps the default; 网关模式's 登记 (phone_link.py) has its own, so the two
    never show the same digits."""
    digest = hashlib.sha256(label + phone_id + mac_id + n_p + n_m).digest()
    return f'{int.from_bytes(digest[:4], "big") % 1000000:06d}'


def commitment(n_m):
    return hashlib.sha256(n_m).hexdigest()


def hex32(value, what):
    if not isinstance(value, str) or len(value) != 64:
        raise LinkError('invalid', f'{what} must be 64 hex digits')
    try:
        return bytes.fromhex(value)
    except ValueError:
        raise LinkError('invalid', f'{what} must be 64 hex digits') from None


class Lockout:
    """Failed pairings per source (the remote address): LOCK_FAILURES within LOCK_WINDOW_S pause
    pairing from that source for LOCK_PAUSE_S."""

    def __init__(self, failures=LOCK_FAILURES, window=LOCK_WINDOW_S, pause=LOCK_PAUSE_S, clock=time.monotonic):
        self.failures, self.window, self.pause, self.clock = failures, window, pause, clock
        self.history, self.until = {}, {}

    def remaining(self, source):
        """Seconds the source is still paused for (0: it may pair)."""
        left = self.until.get(source, 0) - self.clock()
        if left <= 0:
            self.until.pop(source, None)
            return 0
        return left

    def fail(self, source):
        now = self.clock()
        recent = [t for t in self.history.get(source, []) if now - t < self.window] + [now]
        if len(recent) >= self.failures:
            self.until[source] = now + self.pause
            recent = []
        self.history[source] = recent

    def succeed(self, source):
        self.history.pop(source, None)


@dataclass(frozen=True)
class PairingRequest:
    """What the phone shows the person: the computer's name and platform, the six digits, and the
    grants to tick (all ticked by default, §4 step 6)."""
    name: str
    platform: str
    computer_id: str
    code: str
    grants: tuple


class Confirmer:
    """The phone-side confirmation UI. confirm() shows the request and returns the grants the person
    left ticked when they pressed “一致”, or None for “不一致” (it may be cancelled on timeout or when
    the computer goes away: then nothing it returns is used). `timeout`: how long it gets when that is
    less than the gateway's pair_timeout."""
    timeout = TIMEOUT_S

    pending = {}             # request number -> (future, PairingRequest), for those that show several

    async def confirm(self, request):
        raise NotImplementedError

    def confirm_code(self, code):
        """“一致” from someone who read the digits off the computer (`rungic-link confirm`): the request
        showing exactly these, or None."""
        for number_, (future, request) in list(self.pending.items()):
            if not future.done() and request.grants and hmac.compare_digest(request.code, code):
                return request if self.answer(number_, True, None) else None
        return None

    def finished(self, request, paired, reason=None):
        """The pairing `request` ended: paired, or not and `reason` says why (one of ENDINGS)."""


class AutoConfirmer(Confirmer):
    """Confirms every request with the given grants (default: all offered). Tests only."""

    def __init__(self, grants=None, answer=True):
        self.grants, self.answer, self.requests = grants, answer, []

    async def confirm(self, request):
        self.requests.append(request)
        if not self.answer:
            return None
        return list(request.grants if self.grants is None else self.grants)


def computer_fields(frame):
    name = frame.get('name')
    if not isinstance(name, str) or not name.strip() or len(name) > 64:
        raise LinkError('invalid', 'name must be 1 to 64 characters')
    name = ''.join(c for c in name.strip() if c.isprintable())
    platform = frame.get('platform')
    if platform not in PLATFORMS:
        raise LinkError('invalid', f'platform must be one of {", ".join(PLATFORMS)}')
    try:
        der = base64.b64decode(frame.get('cert') or '', validate=True)
    except (binascii.Error, TypeError, ValueError):
        raise LinkError('invalid', 'cert must be base64 DER') from None
    try:
        check_certificate(der)
    except ValueError as e:
        raise LinkError('invalid', f'cert: {e}') from None
    commit = frame.get('commit')
    hex32(commit, 'commit')
    return name, platform, der, commit.lower()


def outcome(decision):
    """The Confirmer's grants, or None: not decided yet, “不一致”, cancelled or failed (a broken
    confirmation UI never pairs)."""
    if not decision.done() or decision.cancelled() or decision.exception() is not None:
        return None
    return decision.result()


async def serve(gateway, reader, write, source):
    """One rl-pair/1 connection. `gateway` gives: phone_id (hex), name, pair_confirmer() (the Confirmer
    of a new pairing, or raises the LinkError why there is none: not_pairing when the phone is not in
    pairing mode), pairing_open(), phones_field() (info's `phones`, or nothing), offered (the grants a
    pairing offers), lockout, pairing_claim(computer_id, supersede) -> a claim or None (busy) and pairing_release(claim) (one
    pairing at a time; supersede() is called when a newer attempt of the same computer takes the
    claim over), paired(der, name, platform, grants) and pair_timeout. Returns when the connection
    should close."""
    loop = asyncio.get_running_loop()
    state = {}                 # name, platform, der, computer, commit, n_p, then code and decision
    decision = frame_task = claim = None
    superseded = loop.create_future()
    deadline = loop.time() + min(gateway.pair_timeout, IDLE_S)     # an idle probe is not kept open
    shown = succeeded = False
    reason = 'left'            # how a shown request ends unless something else is known (ENDINGS)

    def supersede():
        if not superseded.done():
            superseded.set_result(None)

    async def give_way(request_id):
        # The newer attempt holds the claim already. The Confirmer's request ends now, not after a
        # write to a connection that may be dead (that write gets a few seconds at most).
        if decision is not None:
            decision.cancel()
        try:
            await asyncio.wait_for(write(error(request_id, 'superseded', 'a newer pairing from this computer replaced this one')), 5)
        except (asyncio.TimeoutError, ConnectionError, OSError):
            pass
    try:
        while True:
            if frame_task is None:
                frame_task = asyncio.ensure_future(read_frame(reader))
            waits = {frame_task, superseded} | ({decision} if decision is not None and not decision.done() else set())
            done, _ = await asyncio.wait(waits, timeout=max(0.0, deadline - loop.time()), return_when=asyncio.FIRST_COMPLETED)
            if superseded.done():
                await give_way(None)
                return
            if not done and not state:
                return
            if not done or (decision in done and outcome(decision) is None):
                # §4 step 7: the phone said “不一致”, or the time is up: rejected, and the connection ends.
                reason = 'timeout' if not done else 'rejected'
                await write(error(None, 'rejected', 'pairing timed out' if not done else 'rejected on the phone'))
                return
            if frame_task not in done:
                continue           # the phone confirmed first: wait for the computer's pair.confirm
            task, frame_task = frame_task, None
            try:
                frame = task.result()
            except FramingError as e:
                await write(error(None, 'invalid', str(e)))
                if e.fatal:
                    return
                continue
            if frame is None:
                return
            try:
                request_id, op = check_request(frame)
            except LinkError as e:
                await write(error(frame.get('id') if isinstance(frame.get('id'), int) else None, e.code, e.message))
                continue
            try:
                if op == 'info':
                    await write(ok(request_id, v=1, product='rungic-link', name=gateway.name,
                                   phoneId=gateway.phone_id, pairing=gateway.pairing_open(),
                                   **await gateway.phones_field()))
                elif op == 'pair.begin':
                    if state:
                        raise LinkError('invalid', 'pairing already begun on this connection')
                    confirmer = gateway.pair_confirmer()
                    left = gateway.lockout.remaining(source)
                    if left:
                        raise LinkError('busy', f'too many failed pairings; try again in {int(left // 60) + 1} min')
                    name, platform, der, commit = computer_fields(frame)
                    computer = cert_id(der)
                    claim = gateway.pairing_claim(computer, supersede)
                    if claim is None:
                        raise LinkError('busy', 'another computer is pairing')
                    n_p = secrets.token_bytes(32)
                    state.update(name=name, platform=platform, der=der, computer=computer, commit=commit, n_p=n_p,
                                 confirmer=confirmer)
                    await write(ok(request_id, nonce=n_p.hex()))
                elif op == 'pair.reveal':
                    if not state or 'code' in state:
                        raise LinkError('invalid', 'pair.reveal comes once, after pair.begin')
                    n_m = hex32(frame.get('nonce'), 'nonce')
                    if not hmac.compare_digest(commitment(n_m), state['commit']):
                        gateway.lockout.fail(source)
                        await write(error(request_id, 'bad_commit', 'the nonce does not match the commitment'))
                        return
                    computer = state['computer']
                    state['code'] = pair_code(bytes.fromhex(gateway.phone_id), bytes.fromhex(computer), state['n_p'], n_m)
                    request = PairingRequest(state['name'], state['platform'], computer, state['code'], gateway.offered)
                    state['request'] = request
                    decision = asyncio.ensure_future(state['confirmer'].confirm(request))
                    shown = True
                    deadline = loop.time() + min(gateway.pair_timeout, state['confirmer'].timeout)
                    await write(ok(request_id))
                elif op == 'pair.confirm':
                    if decision is None:
                        raise LinkError('invalid', 'pair.confirm comes after pair.reveal')
                    # While the phone decides, the computer going away (or sending anything) ends the
                    # request at once: the phone's confirmation closes and the next computer can pair.
                    # Before, it held the pairing until the timeout. A newer attempt of the same
                    # computer still supersedes this one.
                    frame_task = asyncio.ensure_future(read_frame(reader))
                    done, _ = await asyncio.wait({decision, superseded, frame_task},
                                                 timeout=max(0.0, deadline - loop.time()),
                                                 return_when=asyncio.FIRST_COMPLETED)
                    if superseded.done():
                        await give_way(request_id)
                        return
                    if decision not in done and frame_task in done:
                        return             # not paired ('left'): finished() below tells the phone
                    grants = outcome(decision)     # None: 不一致, not decided in time, or failed
                    if grants is None:
                        reason = 'rejected' if decision.done() else 'timeout'
                        await write(error(request_id, 'rejected', 'not confirmed on the phone'))
                        return
                    grants = [g for g in gateway.offered if g in grants]
                    gateway.paired(state['der'], state['name'], state['platform'], grants)
                    succeeded = True
                    gateway.lockout.succeed(source)
                    await write(ok(request_id, grants=grants))
                    return
                else:
                    raise LinkError('invalid', f'{op} is not an rl-pair/1 request')
            except LinkError as e:
                await write(error(request_id, e.code, e.message))
    finally:
        for task in (frame_task, decision):
            if task is not None and not task.done():
                task.cancel()
        # A superseded attempt is not a failure: the same computer started again, and its newer
        # attempt counts if that one fails. Counting it would lock out a person whose computer
        # retried a few times while they were away from the phone.
        if shown and not succeeded and not superseded.done():
            gateway.lockout.fail(source)
        if shown:
            state['confirmer'].finished(state['request'], succeeded,
                                        None if succeeded else 'superseded' if superseded.done() else reason)
        if claim is not None:
            gateway.pairing_release(claim)
