# SPDX-License-Identifier: MIT
"""Several phones on one host (docs/123 §4 `phones`, §10 几台手机), offline: one gateway instance per phone.
`info` lists the phones of all of them, and `rungic-gateway` adds a phone, restarts, shows and forgets the
right instance. The helpers are test_phone_link.py's stand-ins; the last test runs two real `serve`
processes with folders of their own on loopback, as systemd starts them."""
import contextlib
import json
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import pytest

import test_phone_link as support
from test_phone_confirm import pairing_in_background
from test_phone_link import Helper, Prompt, Running, confirm_on, events_of, make_gateway, wait_for
from test_rungic_gateway import FakeLinger, free_port, gw

from rungic_link import phone_link  # noqa: E402
from rungic_link.client import Client, LinkFailure  # noqa: E402
from rungic_link.identity import Paths  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]


@pytest.fixture
def home(monkeypatch):
    """A home and a runtime folder of its own (short: unix socket paths)."""
    with tempfile.TemporaryDirectory(prefix='sp-') as folder:
        root = Path(folder)
        for name in ('XDG_DATA_HOME', 'XDG_STATE_HOME', 'XDG_CONFIG_HOME', *support.PHONE_VARIABLES):
            monkeypatch.delenv(name, raising=False)
        monkeypatch.setenv('HOME', str(root / 'home'))
        monkeypatch.setenv('XDG_RUNTIME_DIR', str(root / 'run'))
        monkeypatch.setattr(gw, 'LIB', root / 'home/.local/lib/rungic-gateway')
        monkeypatch.setattr(gw, 'BIN', root / 'home/.local/bin/rungic-gateway')
        (root / 'home').mkdir()
        (root / 'run').mkdir()
        yield root


# ---- `phones` in info ------------------------------------------------------------------------------------

def running_instance(port, **kwargs):
    """The gateway of rungic-gateway's instance `port`, with the environment `serve` gives it (its folders,
    the user's runtime folder); it listens on any free port of 127.0.0.1."""
    instance = gw.Instance.of(port)
    instance.prepare()
    environ = instance.phone_environment()
    paths = phone_link_paths(environ)
    kwargs.setdefault('phone_link', lambda g: phone_link.PhoneLink.from_env(g, environ))
    return Running(make_gateway(paths, **kwargs))


def phone_link_paths(environ):
    return Paths(Path(environ['XDG_CONFIG_HOME']) / 'rungic-link', Path(environ['XDG_STATE_HOME']) / 'rungic-link',
                 Path(environ['XDG_RUNTIME_DIR']))


def register(folder, running, name):
    """A phone called `name` registered with that gateway."""
    helper = Helper(folder / f'helper-{name}', running.where, name=name)
    prompt = Prompt(running.gateway.paths, gateway=running.gateway)
    try:
        assert helper.register()[1]['ok']
        assert wait_for(lambda: any(e.get('event') == 'phone.registered' for e in prompt.events))
    finally:
        prompt.close()
    return helper


def entry(running, name, connected, pairing):
    return {'name': name, 'phoneId': running.gateway.phone_id, 'port': running.where[1], 'connected': connected,
            'pairing': pairing}


def test_info_lists_the_phones_of_every_gateway_here_only_when_another_one_has_a_phone(home):
    computer = Client(home / 'computer')
    with running_instance(47390) as first, running_instance(47392) as second:
        def in_order(*entries):
            return sorted(entries, key=lambda e: e['port'])
        assert 'phones' not in computer.info(first.where) and 'phones' not in computer.info(second.where)
        x70 = register(home, first, 'X70')
        x70.control(dial=0)
        # one phone here: its own gateway answers exactly as before
        assert computer.info(first.where) == {'id': 1, 'ok': True, 'v': 1, 'product': 'rungic-link', 'name': 'X70',
                                              'phoneId': first.gateway.phone_id, 'pairing': True}
        assert computer.info(second.where)['phones'] == [entry(first, 'X70', True, True)]     # without a phone itself
        g100s = register(home, second, 'G100S')
        both = in_order(entry(first, 'X70', True, True), entry(second, 'G100S', False, False))   # registered, not connected
        assert computer.info(first.where)['phones'] == both
        assert computer.info(second.where) == {'id': 1, 'ok': True, 'v': 1, 'product': 'rungic-link', 'name': 'G100S',
                                               'phoneId': second.gateway.phone_id, 'pairing': False, 'phones': both}
        g100s.control(dial=0)
        assert computer.info(first.where)['phones'] == in_order(entry(first, 'X70', True, True), entry(second, 'G100S', True, True))
        # paused (three refusals in a row): connected, but it takes no pairing now
        for _ in range(phone_link.PAIR_FAILS):
            second.loop.call_soon_threadsafe(second.gateway.phone.pairing_ended, False)
        assert wait_for(lambda: second.gateway.phone.paused_until)
        assert computer.info(first.where)['phones'] == in_order(entry(first, 'X70', True, True), entry(second, 'G100S', True, False))
        second.loop.call_soon_threadsafe(second.gateway.phone.forget, 'gateway')
        assert wait_for(lambda: second.gateway.phone.store.phone is None)
        assert 'phones' not in computer.info(first.where)
    assert not list((home / 'run').glob('*/rungic-link.sock'))


def test_the_list_goes_by_port_whichever_gateway_answers(home):
    computer = Client(home / 'computer')
    with running_instance(47390) as a, running_instance(47392) as b, running_instance(47394) as c:
        for n, running in enumerate((a, b, c)):
            register(home, running, f'phone {n}')
        lists = [computer.info(running.where)['phones'] for running in (a, b, c)]
        assert lists[0] == lists[1] == lists[2]
        assert [p['port'] for p in lists[0]] == sorted(running.where[1] for running in (a, b, c))


@contextlib.contextmanager
def listening(path, answer=None):
    """A control socket that takes connections and says `answer` to each request (None: nothing, a hung gateway)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    server, held = socket.socket(socket.AF_UNIX), []
    server.bind(str(path))
    server.listen(8)

    def accept():
        with contextlib.suppress(OSError):
            while True:
                conn, _ = server.accept()
                held.append(conn)
                if answer is not None:
                    conn.recv(4096)
                    conn.sendall(answer)
    threading.Thread(target=accept, daemon=True).start()
    try:
        yield
    finally:
        server.shutdown(socket.SHUT_RDWR)
        for sock in (server, *held):
            sock.close()


def test_dead_and_hung_gateways_are_left_out_within_half_a_second(home):
    computer, run = Client(home / 'computer'), home / 'run'
    with running_instance(47390) as first, running_instance(47392) as second:
        register(home, first, 'X70')
        dead = socket.socket(socket.AF_UNIX)               # its process is gone, its socket file is still there
        (run / 'rungic-gateway-47394').mkdir()
        dead.bind(str(run / 'rungic-gateway-47394/rungic-link.sock'))
        dead.close()
        odd = {47402: b'not json\n', 47404: b'[]\n', 47406: b'{"id":1,"ok":false,"error":{"code":"invalid"}}\n',
               47408: b'{"id":1,"ok":true,"phone":{"name":"?"}}\n'}
        with contextlib.ExitStack() as stack:
            for port in (47396, 47400, 47410, 47412):                           # one after another would take 2 s
                stack.enter_context(listening(run / f'rungic-gateway-{port}/rungic-link.sock'))
            for port, answer in odd.items():
                stack.enter_context(listening(run / f'rungic-gateway-{port}/rungic-link.sock', answer))
            started = time.monotonic()
            assert 'phones' not in computer.info(first.where)
            took = time.monotonic() - started
            assert phone_link.SIBLING_WAIT_S == 0.5 and 0.45 <= took < 1.3, took
            register(home, second, 'G100S')
            assert {p['name'] for p in computer.info(first.where)['phones']} == {'X70', 'G100S'}


def test_a_gateway_on_the_phone_itself_never_sends_phones(home):
    """§10a (RUNGIC_PHONE_CONFIRM): even with other gateways beside it."""
    with running_instance(47390) as other:
        register(home, other, 'X70')
        environ = {'RUNGIC_PHONE_CONFIRM': str(home / 'confirm'), 'RUNGIC_USER_RUNTIME_DIR': str(home / 'run')}
        paths = phone_link_paths({'XDG_CONFIG_HOME': home / 'c', 'XDG_STATE_HOME': home / 's', 'XDG_RUNTIME_DIR': home / 'run'})
        with Running(make_gateway(paths, phone_link=lambda g: phone_link.PhoneLink.from_env(g, environ))) as own:
            assert 'phones' not in Client(home / 'computer').info(own.where)


# ---- rungic-gateway confirm ------------------------------------------------------------------------------

def test_confirm_finds_the_gateway_that_shows_the_digits_and_leaves_the_others_alone(home, capsys):
    with running_instance(47390) as first, running_instance(47392) as second:
        x70, g100s = register(home, first, 'X70'), register(home, second, 'G100S')
        x70.control(dial=0)
        g100s.control(dial=0)
        assert gw.main(['confirm', '123456']) == 1
        assert '没有电脑在等配对' in capsys.readouterr().err
        for name in ('mac', 'phone'):                 # their paired-phones list
            (home / name).mkdir()
        code_a, results_a, waiting_a = pairing_in_background(home, first, 'mac')
        code_b, results_b, waiting_b = pairing_in_background(home, second, 'phone')
        assert code_a != code_b                       # one in a million: run it again
        wrong = next(f'{n:06d}' for n in range(3) if f'{n:06d}' not in (code_a, code_b))
        assert gw.main(['confirm', wrong]) == 1 and '不一样' in capsys.readouterr().err
        assert gw.main(['confirm', '12345']) == 1 and '六位' in capsys.readouterr().err
        assert gw.main(['--port', '47390', 'confirm', code_b]) == 1 and '不一样' in capsys.readouterr().err
        assert not results_a and not results_b
        assert gw.main(['confirm', code_b[:3], code_b[3:]]) == 0             # no port: as the computer shows them
        said = capsys.readouterr().out
        assert 'phone' in said and '「G100S」' in said and '47392' in said
        waiting_b.join(10)
        assert results_b[0]['code'] == code_b
        assert [p['name'] for p in second.gateway.store.all()] == ['phone']
        assert not results_a and first.gateway.store.all() == [] and waiting_a.is_alive()      # still waiting there
        assert gw.main(['confirm', code_a]) == 0
        waiting_a.join(10)
        assert [p['name'] for p in first.gateway.store.all()] == ['mac']
    assert gw.main(['confirm', '123456']) == 1 and '没在运行' in capsys.readouterr().err


# ---- the host tool ---------------------------------------------------------------------------------------

class Systemctl:
    """`systemctl --user` on a list of its own: what is enabled, every call."""

    def __init__(self):
        self.calls, self.enabled = [], set()

    def __call__(self, *args):
        self.calls.append(args)
        if args[0] == 'enable':
            self.enabled.add(args[1])
        if args[0] == 'is-enabled' and args[1] not in self.enabled:
            raise gw.GatewayError(f'systemctl --user is-enabled {args[1]}: disabled')
        return subprocess.CompletedProcess(args, 0, 'enabled\n' if args[0] == 'is-enabled' else '', '')

    def of(self, *verbs):
        return [args for args in self.calls if args[0] in verbs]


class Host:
    """This computer for rungic-gateway: its systemd, linger, adb and ports are stand-ins."""

    def __init__(self, root):
        self.ctl, self.said, self.asked, self.busy = Systemctl(), [], [], set()
        self.root, self.down = root, set()

        def adb():
            raise gw.GatewayError('adb not found')
        self.common = dict(ctl=self.ctl, out=self.said.append, pair=lambda i: self.asked.append(i.port) or 0,
                           find=lambda: ('192.0.2.14', '198.51.100.3'), ready=lambda i: i.port not in self.down,
                           linger=FakeLinger(root / 'linger'), adb=adb)

    def install(self, port=47390, wait=False):
        return gw.install(gw.Instance.of(port), wait, **self.common)

    def add_phone(self, port=None):
        return gw.add_phone(port, free=lambda p, host: p not in self.busy, **self.common)


@pytest.fixture
def computer(home):
    return Host(home)


def give_phone(port, name):
    instance = gw.Instance.of(port)
    instance.prepare()
    gw.write_private(instance.phone, json.dumps({'id': 'a' * 64, 'name': name}, ensure_ascii=False).encode())
    return instance


def test_add_phone_makes_the_next_instance_and_disturbs_no_other(computer):
    computer.install()
    x70 = give_phone(47390, 'X70')
    before = {p: p.read_bytes() for p in x70.data.rglob('*') if p.is_file()}
    code = {p: p.stat().st_mtime_ns for p in gw.LIB.rglob('*')}
    computer.ctl.calls.clear()
    computer.said.clear()
    assert computer.add_phone() == 0
    assert computer.ctl.calls == [('enable', 'rungic-gateway@47392.service'), ('start', 'rungic-gateway@47392.service')]
    second = gw.Instance.of(47392)
    assert json.loads(second.settings.read_text()) == {'listen': '0.0.0.0', 'port': 47392}
    assert json.loads(second.screen_config.read_text())['port'] == 47393
    assert second.screen_config.read_bytes() != x70.screen_config.read_bytes()            # a login of its own
    assert any('Rungic 助手' in line and '192.0.2.14:47392' in line for line in computer.said)
    assert any('198.51.100.3' in line and '列出这台主机上的手机' in line for line in computer.said)
    assert computer.asked == [47392]                                                       # waits for the phone there
    assert {p: p.read_bytes() for p in x70.data.rglob('*') if p.is_file()} == before
    assert {p: p.stat().st_mtime_ns for p in gw.LIB.rglob('*')} == code
    # nobody registered: the next add-phone goes on with that instance, and so does a bare pair-phone
    assert computer.add_phone() == 0
    assert computer.asked == [47392, 47392] and gw.instances() == [47390, 47392]
    assert gw.which_instance('pair-phone', empty=True).port == 47392
    # its folder is there, stopped or not: never given to another phone, whatever listens now
    give_phone(47392, 'G100S')
    computer.add_phone()
    assert computer.asked[-1] == 47394


def test_add_phone_skips_busy_ports_and_the_cables(computer):
    computer.install()
    give_phone(47390, 'X70')
    computer.busy = {47392, 47395}                     # one's own port, the other's screen port
    computer.add_phone()
    assert computer.asked == [47396]
    give_phone(47396, 'B')
    computer.add_phone()
    assert computer.asked[-1] == 47400                 # not 47398, the cable's port on the phone
    # a step-0 instance has its phone by adb forward: not taken for another one
    give_phone(47400, 'C')
    forwarded = gw.Instance.of(47402)
    forwarded.prepare()
    forwarded.forwarded.write_text('{}')
    computer.add_phone()
    assert computer.asked[-1] == 47404


def test_a_port_in_use_on_any_address_is_busy():
    with socket.create_server(('127.0.0.1', 0)) as server:
        port = server.getsockname()[1]
        assert not gw.port_free(port, '0.0.0.0')
    assert gw.port_free(port, '0.0.0.0')


def test_add_phone_needs_the_new_install_and_an_empty_port(computer):
    with pytest.raises(gw.GatewayError, match='先在 rungic-link'):
        computer.add_phone()
    assert gw.instances() == [] and computer.ctl.calls == []
    computer.install()
    give_phone(47390, 'X70')
    with pytest.raises(gw.GatewayError, match='47390 的网关已经有手机了'):
        computer.add_phone(47390)
    computer.add_phone(47500)
    assert computer.asked == [47500]


def test_a_new_instance_is_never_beside_another_nor_on_the_cables_port(computer, capsys):
    computer.install()
    computer.ctl.calls.clear()
    for port, why in ((47391, '挨着端口 47390'), (47389, '挨着端口 47390'), (47398, '47398 是数据线'), (47397, '47398 是数据线')):
        for do in (computer.install, computer.add_phone):
            with pytest.raises(gw.GatewayError, match=why):
                do(port)
        for words in (['run'], ['serve'], ['pair'], ['link', 'status']):          # each would make its folders
            assert gw.main(['--port', str(port), *words]) == 1
            assert why in capsys.readouterr().err
    assert gw.instances() == [47390] and computer.ctl.calls == []
    # one that is there already (an older rungic-gateway made it) still runs and is updated
    gw.Instance.of(47391).data.mkdir()
    gw.Instance.of(47391).prepare()
    computer.install(47391)


def test_install_restarts_every_enabled_instance_on_the_new_code(computer):
    computer.install()
    for port, name in ((47390, 'X70'), (47392, 'G100S'), (47394, 'old')):
        give_phone(port, name)
    computer.ctl.enabled = {'rungic-gateway@47390.service', 'rungic-gateway@47392.service'}     # 47394: rolled back
    computer.ctl.calls.clear()
    computer.said.clear()
    computer.install()
    assert computer.ctl.of('restart', 'start') == [('restart', 'rungic-gateway@47390.service'),
                                                   ('restart', 'rungic-gateway@47392.service')]
    assert any('47392' in line and '重启' in line for line in computer.said)
    # one that does not come up is named, and the others have been restarted all the same
    computer.ctl.enabled.add('rungic-gateway@47394.service')
    computer.ctl.calls.clear()
    computer.down = {47392}
    with pytest.raises(gw.GatewayError, match='did not come up: rungic-gateway@47392.service '):
        computer.install()
    assert len(computer.ctl.of('restart')) == 3


def test_a_reinstall_while_adb_is_down_keeps_the_recorded_one(computer, home):
    """adb.json is how the cable finds this computer's adb: without its server at that moment it stays."""
    computer.install()
    instance, adb = gw.Instance.of(47390), home / 'adb'
    adb.write_text('')
    gw.write_private(instance.adb_file, json.dumps({'adb': [str(adb)], 'port': 5037}).encode())
    kept = instance.adb_file.read_bytes()
    computer.install()                                 # not executable: not an adb any more
    assert not instance.adb_file.exists()
    adb.chmod(0o755)
    gw.write_private(instance.adb_file, kept)
    computer.said.clear()
    computer.install()
    assert instance.adb_file.read_bytes() == kept and any(str(adb) in line for line in computer.said)


def test_status_and_forget_phone_with_several_phones(home, monkeypatch, capsys):
    monkeypatch.setattr(gw, 'systemctl', Systemctl())
    monkeypatch.setattr(gw, 'Linger', lambda: FakeLinger(home / 'linger'))
    assert gw.main(['status']) == 3 and '47390' in capsys.readouterr().out                # nothing here
    with running_instance(47390) as first, running_instance(47392) as second:
        register(home, first, 'X70')
        first_only = gw.main(['status']), capsys.readouterr().out
        assert first_only[0] == 0 and '手机：X70' in first_only[1] and '没登记（rungic-gateway --port 47392 pair-phone）' in first_only[1]
        register(home, second, 'G100S')
        assert gw.main(['status']) == 0
        said = capsys.readouterr().out
        assert said.index('手机：X70') < said.index('手机：G100S') and '\n\n网关：G100S' in said
        assert gw.main(['--port', '47392', 'status']) == 0
        said = capsys.readouterr().out
        assert '手机：G100S' in said and '手机：X70' not in said
        for words in ('forget-phone', 'pair-phone'):                                      # which one?
            assert gw.main([words]) == 1
            said = capsys.readouterr().err
            assert f'「X70」rungic-gateway --port 47390 {words}' in said and f'「G100S」rungic-gateway --port 47392 {words}' in said
        assert first.gateway.phone.store.phone and second.gateway.phone.store.phone
        assert gw.main(['--port', '47392', 'forget-phone']) == 0 and 'G100S' in capsys.readouterr().out
        assert first.gateway.phone.store.phone and second.gateway.phone.store.phone is None
        assert gw.main(['forget-phone']) == 0 and 'X70' in capsys.readouterr().out         # the only one left
    assert gw.main(['status']) == 3


# ---- two real instances ----------------------------------------------------------------------------------

class Serving:
    """`rungic-gateway --port N serve` as the unit runs it: a process of its own, on loopback."""

    def __init__(self, port):
        self.instance = gw.Instance.of(port)
        self.instance.prepare()
        gw.write_private(self.instance.settings, json.dumps({'listen': '127.0.0.1', 'port': port}).encode())
        self.where = ('127.0.0.1', port)
        self.process = subprocess.Popen([sys.executable, str(ROOT / 'gateway/bin/rungic-gateway'), '--port', str(port), 'serve'],
                                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        assert gw.wait_for_control(self.instance, 30)

    def register(self, folder, name):
        helper = Helper(folder / f'helper-{name}', self.where, name=name, token=f'token-of-{name}-0123456789'.encode())
        control = gw.Control(self.instance)
        try:
            control.request('phone.register')

            def answer():
                while (event := control.receive(20)) and event.get('event') != 'phone.registered':
                    if event.get('event') == 'phone.request':
                        control.send({'id': 0, 'op': 'phone.answer', 'request': event['request'], 'accept': True})
            thread = threading.Thread(target=answer, daemon=True)
            thread.start()
            assert helper.register()[1]['ok']
            thread.join(20)
        finally:
            control.close()
        helper.line, hello = helper.control(dial=0)
        assert hello['ok']
        return helper

    def stop(self):
        if self.process.poll() is None:
            self.process.send_signal(signal.SIGTERM)
            try:
                self.process.wait(15)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()


def free_ports():
    while True:
        a, b = sorted((free_port(), free_port()))
        if b - a > 1 and not {a, a + 1, b, b + 1} & {gw.CABLE_PORT}:
            return a, b


def test_two_phones_two_gateways_one_computer(home):
    """The rehearsal of 2026-12-29: each phone keeps to its own gateway in everything, and either one's `info`
    names both."""
    a, b = free_ports()
    serving = []
    try:
        serving.append(first := Serving(a))
        serving.append(second := Serving(b))
        x70, g100s = first.register(home, 'X70'), second.register(home, 'G100S')
        computer = Client(home / 'computer')
        listed = computer.info(first.where)['phones']
        assert [(p['name'], p['port'], p['connected'], p['pairing']) for p in listed] == [('X70', a, True, True), ('G100S', b, True, True)]
        assert listed == computer.info(second.where)['phones'] and len({p['phoneId'] for p in listed}) == 2
        for serve, helper, entry_ in ((second, g100s, listed[1]), (first, x70, listed[0])):
            confirm_on(helper, helper.line)
            paired = computer.pair(serve.where, 'mac', confirm=lambda code, info: True)
            assert paired['phoneId'] == entry_['phoneId']              # the one picked in the list
            if helper is g100s:
                assert not events_of(x70, 'confirm') and events_of(g100s, 'confirm')      # digits on that phone only
        assert {p['id'] for p in computer.phones()} == {p['phoneId'] for p in listed}
        for serve, name in ((first, 'X70'), (second, 'G100S')):
            assert serve.instance.token.read_text() == f'token-of-{name}-0123456789\n'
        connections = [computer.control(serve.where) for serve in (first, second)]
        assert [hello['name'] for _, hello in connections] == ['X70', 'G100S']
        for n in range(phone_link.PAIR_FAILS):                          # refusals pause the second alone
            confirm_on(g100s, g100s.line, accept=False, skip=1 + n, request_id=20 + n)
            with pytest.raises(LinkFailure):
                Client(home / f'other-{n}').pair(second.where, 'other', confirm=lambda code, info: True)
        assert wait_for(lambda: events_of(g100s, 'pairing'))
        assert [p['pairing'] for p in computer.info(first.where)['phones']] == [True, False]
        assert computer.info(first.where)['pairing'] is True and not events_of(x70, 'pairing')
        first.stop()                                                    # the first gone, the second goes on
        info = computer.info(second.where)
        assert 'phones' not in info and info['name'] == 'G100S'
        connection, hello = computer.control(second.where)
        assert hello['phoneLink']['state'] == 'up'
        connection.close()
        for connection, _ in connections:
            connection.close()
    finally:
        for serve in serving:
            serve.stop()
