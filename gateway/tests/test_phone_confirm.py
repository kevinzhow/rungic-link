# SPDX-License-Identifier: MIT
"""The helper on the phone the gateway runs on (docs/123 §10a, RUNGIC_PHONE_CONFIRM), offline: it registers
with the gateway beside it and is only the Confirmer of a computer's pairing and the 配对连接 list. The phone's
services stay this gateway's own local backends: no data connections, no token, nothing about it to Link.
The helper is test_phone_link.py's stand-in; the phone's pairing page is the real one's gateway side
(pairing_page.PairingMode on the control socket)."""
import json
import os
import ssl
import socket
import stat
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

import pytest

import test_phone_link as support
from test_phone_link import Helper, Running, confirm_on, events_of, wait_for

from rungic_link import pairing, pairing_page, phone_link, protocol  # noqa: E402
from rungic_link.client import Client, LinkFailure  # noqa: E402
from rungic_link.gateway import Backends, Gateway, from_settings  # noqa: E402
from rungic_link.identity import Paths  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
VARIABLES = support.PHONE_VARIABLES + (phone_link.CONFIRM_ENV,)
ALL = ('sms', 'calls', 'desktop', 'android')


@pytest.fixture
def home(monkeypatch):
    with tempfile.TemporaryDirectory(prefix='pc-') as folder:      # short: unix socket paths
        root = Path(folder)
        for name in VARIABLES:
            monkeypatch.delenv(name, raising=False)
        monkeypatch.setenv(phone_link.CONFIRM_ENV, str(root / 'config/phone'))
        yield root, Paths(root / 'config', root / 'state', root / 'run')


class Device:
    """The local device backend: answers without the helper."""

    def status(self):
        return {'battery': {'level': 71}}


def make_gateway(paths, **kwargs):
    kwargs.setdefault('sources', [])
    kwargs.setdefault('offered', ALL)                              # the G100: rungic-remote is installed
    kwargs.setdefault('name', 'G100')
    kwargs.setdefault('phone_link', phone_link.PhoneLink.from_env)
    return Gateway(paths, Backends(device=Device()), host='127.0.0.1', port=0, **kwargs)


class Page:
    """The phone's 连接电脑 page, open: answers what it is asked with `accept` (None: leaves it)."""

    def __init__(self, paths, accept=True):
        self.events, self.accept = [], accept
        self.mode = pairing_page.PairingMode(paths, self.event)
        self.info = self.mode.open()

    def event(self, event):
        self.events.append(event)
        if event.get('event') == 'confirm' and self.accept is not None:
            self.mode.answer(event['request'], self.accept, event['grants'])

    def of(self, kind):
        return [e for e in self.events if e.get('event') == kind]

    def close(self, gateway):
        self.mode.close()
        assert wait_for(lambda: gateway.confirmer is None)


def registered(root, paths, running, name='helper'):
    helper = Helper(root / name, running.where, token=None, name='moto g100')
    page = Page(paths)
    try:
        code, done = helper.register()
        assert done['ok'], done
        assert wait_for(lambda: page.of('paired'))                   # told after the helper's own answer
    finally:
        page.close(running.gateway)
    return helper, code, page


def connect(helper):
    line, hello = helper.control(via='local', token_hash=None, dial=0)
    assert hello['ok']
    return line, hello


def negotiated(where, alpn):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
    context.set_alpn_protocols([alpn])
    with context.wrap_socket(socket.create_connection(where, timeout=5)) as sock:
        return sock.selected_alpn_protocol()


# ------------------------------------------------------------------------------------------ registering

def test_the_helper_registers_by_touch_on_the_phones_pairing_page(home):
    """The six digits on both, answered on the 连接电脑 page: no terminal. The page knows it as an ordinary
    request, with nothing to allow; the gateway keeps its own name."""
    root, paths = home
    with Running(make_gateway(paths)) as running:
        helper, code, page = registered(root, paths, running)
        shown, = page.of('confirm')
        assert shown['code'] == code and shown['name'] == phone_link.HELPER_NAME and shown['grants'] == []
        assert shown['computerId'] == helper.id and shown['platform'] == 'android'
        assert [e['request'] for e in page.of('paired')] == [shown['request']]
        kept = root / 'config/phone/phone.json'
        assert json.loads(kept.read_text())['id'] == helper.id
        assert stat.S_IMODE(kept.stat().st_mode) == 0o600
        assert running.gateway.name == 'G100' and not paths.settings.exists()
        assert running.gateway.store.all() == []                     # not a paired computer


def test_nobody_registers_while_the_pairing_page_is_closed(home):
    """Any app on the phone reaches 127.0.0.1: without the page open there is nobody to say 一致."""
    root, paths = home
    with Running(make_gateway(paths)) as running:
        helper = Helper(root / 'helper', running.where, token=None)
        line = helper.connect(phone_link.ALPN_REGISTER, certificate=False)
        info = helper.ask(line, 1, 'info')
        line.close()
        assert info['role'] == 'confirm' and info['registering'] is False
        code, refused = helper.register()
        assert code is None and refused['error']['code'] == 'not_pairing'
        assert not (root / 'config/phone/phone.json').exists()


@pytest.mark.parametrize('how', ['不一致', 'the page closes', 'the helper hangs up'])
def test_a_registration_not_confirmed_on_both_sides_keeps_nothing(home, how):
    root, paths = home
    with Running(make_gateway(paths)) as running:
        helper = Helper(root / 'helper', running.where, token=None)
        page = Page(paths, accept=False if how == '不一致' else None)
        if how == 'the helper hangs up':
            helper.register(agree=False)
            assert wait_for(lambda: page.of('failed'))
            assert page.of('failed')[0]['reason'] == 'left'
        else:
            if how == 'the page closes':
                threading.Thread(target=lambda: wait_for(lambda: page.of('confirm')) and page.mode.close(), daemon=True).start()
            _, done = helper.register()
            assert done['ok'] is False and done['error']['code'] == 'declined'
        assert running.gateway.phone.store.phone is None
        assert wait_for(lambda: running.gateway._pairing is None)      # the next pairing is not refused
        page.close(running.gateway)


def test_a_reinstalled_helper_registers_again_and_replaces_the_old_one(home):
    """No forget-phone on a command line: the person confirming the digits on the phone is enough."""
    root, paths = home
    with Running(make_gateway(paths)) as running:
        old, _, _ = registered(root, paths, running, 'old')
        connect(old)
        new, _, _ = registered(root, paths, running, 'new')
        assert wait_for(lambda: {'event': 'forgotten'} in old.events)
        connect(new)
        assert running.gateway.phone.store.phone['id'] == new.id
        with pytest.raises((ssl.SSLError, ConnectionError, OSError, ValueError)):
            line = old.connect(phone_link.ALPN_PHONE)
            line.send({'id': 1, 'op': 'hello', 'name': 'old', 'via': 'wifi', 'tokenHash': None})
            line.receive()


def test_a_computer_pairing_and_a_registration_do_not_share_the_page(home):
    root, paths = home
    with Running(make_gateway(paths)) as running:
        page = Page(paths, accept=None)
        computer = Client(root / 'computer')
        thread = threading.Thread(target=lambda: pytest.raises(
            LinkFailure, computer.pair, running.where, 'host-a', confirm=lambda code, info: True), daemon=True)
        thread.start()
        assert wait_for(lambda: page.of('confirm'))
        _, refused = Helper(root / 'helper', running.where, token=None).register()
        assert refused['error']['code'] == 'busy'
        page.close(running.gateway)
        thread.join(10)


# ------------------------------------------------------------------------------------------ pairing

def test_pairing_is_always_open_while_the_helper_is_connected_and_the_backends_stay_local(home):
    root, paths = home
    gateway = make_gateway(paths)
    with Running(gateway) as running:
        helper, _, _ = registered(root, paths, running)
        computer = Client(root / 'computer')
        assert computer.info(running.where)['pairing'] is False         # not connected: as without the helper
        with pytest.raises(LinkFailure) as refused:
            computer.pair(running.where, 'host-a', confirm=lambda code, info: True)
        assert refused.value.code == 'not_pairing'

        line, hello = connect(helper)
        assert hello['sendToken'] is False and hello['pairing'] == {'state': 'open'}
        assert gateway.phone.store.phone['via'] == 'local'
        assert computer.info(running.where)['pairing'] is True
        confirm_on(helper, line, grants=['sms', 'calls', 'desktop'])
        paired = computer.pair(running.where, 'host-a', confirm=lambda code, info: True)
        shown, = events_of(helper, 'confirm')
        assert shown['code'] == paired['code'] and shown['grants'] == list(ALL)
        assert paired['grants'] == ['sms', 'calls', 'desktop']

        connection, hello = computer.control(running.where)
        assert hello['device']['battery'] == {'level': 71} and 'phoneLink' not in hello
        peer, = helper.request('link.peers')['peers']
        assert peer['name'] == 'host-a' and peer['online'] is True
        assert helper.request('link.grant', peer=peer['id'], grant='android', allow=True)['peer']['grants'] == list(ALL)

        line.close()                                                  # the helper goes: Link does not notice
        assert wait_for(lambda: gateway.phone.control is None)
        connection.send({'id': 5, 'op': 'device.status'})
        while (reply := connection.receive()).get('id') != 5:
            assert reply.get('event') != 'phone.link'
        assert reply['ok'] and reply['battery'] == {'level': 71} and 'phoneLink' not in reply
        assert computer.info(running.where)['pairing'] is False

        connect(helper)                                               # and comes back: open again
        assert computer.info(running.where)['pairing'] is True
        assert helper.request('link.forget', peer=peer['id'])['ok'] and gateway.store.all() == []
        connection.close()


def test_the_phones_page_comes_first_while_open_with_its_own_two_minutes(home):
    root, paths = home
    gateway = make_gateway(paths, phone_link=lambda g: phone_link.PhoneLink(g, paths.config / 'phone', pair_wait=0.6))
    with Running(gateway) as running:
        assert gateway.pair_timeout == pairing.TIMEOUT_S
        helper, _, _ = registered(root, paths, running)
        connect(helper)
        computer = Client(root / 'computer')
        page = Page(paths, accept=None)

        def later():
            assert wait_for(lambda: page.of('confirm'))
            threading.Event().wait(1.2)                                 # longer than the helper's requests get
            page.mode.answer(page.of('confirm')[0]['request'], True, ['sms'])
        threading.Thread(target=later, daemon=True).start()
        assert computer.pair(running.where, 'host-a', confirm=lambda code, info: True)['grants'] == ['sms']
        assert events_of(helper, 'confirm') == []
        page.close(gateway)

        for _ in range(3):                                            # nobody answers on the helper: 0.6 s each
            with pytest.raises(LinkFailure):
                computer.pair(running.where, 'host-a', confirm=lambda code, info: True)
        assert wait_for(lambda: events_of(helper, 'pairing'))
        assert events_of(helper, 'pairing')[0]['state'] == 'paused'
        with pytest.raises(LinkFailure) as refused:
            computer.pair(running.where, 'host-a', confirm=lambda code, info: True)
        assert refused.value.code == 'busy'
        assert helper.request('link.pair.resume')['pairing'] == {'state': 'open'}


def test_after_a_gateway_restart_the_same_helper_connects_without_registering(home):
    root, paths = home
    with Running(make_gateway(paths)) as running:
        helper, _, _ = registered(root, paths, running)
        connect(helper)
    with Running(make_gateway(paths)) as running:
        helper.where = running.where
        connect(helper)
        assert Client(root / 'computer').info(running.where)['pairing'] is True


def test_leaving_in_the_helper_returns_to_the_page_alone(home):
    root, paths = home
    with Running(make_gateway(paths)) as running:
        helper, _, _ = registered(root, paths, running)
        connect(helper)
        assert helper.request('phone.leave')['ok']
        assert wait_for(lambda: running.gateway.phone.control is None)
        assert not (root / 'config/phone/phone.json').exists()
        assert Client(root / 'computer').info(running.where)['pairing'] is False


# ------------------------------------------------------------------------------------------ nothing else

def test_no_data_connections_no_token_and_no_push_keys_to_the_helper(home):
    root, paths = home
    with Running(make_gateway(paths)) as running:
        helper, _, _ = registered(root, paths, running)
        assert negotiated(running.where, phone_link.ALPN_DATA) is None
        assert negotiated(running.where, phone_link.ALPN_PHONE) == phone_link.ALPN_PHONE
        connect(helper)
        assert helper.request('token', token='x' * 43)['error']['code'] == 'invalid'
        assert sorted(p.name for p in (root / 'config/phone').iterdir()) == ['phone.json']
        assert not (root / 'run/phone-link.sock').exists()
        running.gateway.store.add(helper.der, 'iPhone', 'ios', ['sms'])
        running.gateway.store.set_push(helper.id, {'voipToken': 'secret-token', 'key': 'secret-key'})
        assert 'secret' not in json.dumps(helper.request('link.peers'))


def test_a_broken_phone_json_does_not_stop_the_gateway(home):
    root, paths = home
    (root / 'config/phone').mkdir(parents=True)
    (root / 'config/phone/phone.json').write_text(json.dumps({'id': 'a' * 64, 'name': 'x', 'cert': 'AAAA'}))
    with Running(make_gateway(paths)) as running:
        assert running.gateway.phone.store.phone is None
        assert Client(root / 'computer').info(running.where)['pairing'] is False


def test_the_phones_unit_turns_it_on_and_the_two_modes_exclude_each_other(home, monkeypatch):
    root, paths = home
    unit = (ROOT / 'gateway/systemd/rungic-link.service').read_text()
    assert f'Environment={phone_link.CONFIRM_ENV}=%E/rungic-link/phone\n' in unit
    assert unit.index('Environment=') < unit.index('EnvironmentFile=')     # the user's file can turn it off
    gateway = from_settings(paths, host='127.0.0.1', port=0, sources=[])
    assert gateway.phone.confirm_only
    monkeypatch.setenv(phone_link.CONFIRM_ENV, '')
    assert from_settings(paths, host='127.0.0.1', port=0, sources=[]).phone is None
    monkeypatch.setenv(phone_link.CONFIRM_ENV, str(root / 'config/phone'))
    monkeypatch.setenv('RUNGIC_PHONE_LINK', str(root / 'phone'))
    with pytest.raises(RuntimeError):
        from_settings(paths, host='127.0.0.1', port=0, sources=[])
