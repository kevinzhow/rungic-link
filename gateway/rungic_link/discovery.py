# SPDX-License-Identifier: MIT
"""Finding the phone on the local network (docs/123 §2): DNS-SD `_rungic-link._tcp` with TXT `v=1`,
`id=<the first 16 hex of the phone's id>`, `name=<the phone's name>`, registered by the Rungic app
through Android's NsdManager. Linux asks for it over the platform bridge (`nsd-register`,
`nsd-unregister`, quality/contracts/platform-bridge.json): the container's pasta neither sends nor
receives multicast, so Linux cannot answer mDNS itself.

The gateway registers once it listens where the local network reaches it, and unregisters when it
stops. Sharing Android's network it listens on 127.0.0.1 only (§8), which no computer reaches: then
nothing is registered. The app holds the registration while its process lives and Android drops it
when the process ends, so the gateway asks again every `refresh` seconds; the app answers an
unchanged registration from what it holds. Without a bridge (the app not running, a computer
without Android) nothing is advertised and the gateway runs on; state changes are logged once.
"""
import asyncio
import ipaddress
import logging
import os
import shutil
import subprocess
import threading

from .backends import transport

log = logging.getLogger('rungic-link')

SERVICE_TYPE = '_rungic-link._tcp'
INSTANCE_BYTES = 63          # a DNS-SD instance name's limit (RFC 6763 §4.1.1)
TXT_NAME_BYTES = 200         # a TXT entry (key=value) is at most 255 bytes
REFRESH_S = 30.0
STOP_TIMEOUT_S = 3.0
DEVICE_ONLY = 'device-backend'
AVAHI_PUBLISH = 'avahi-publish-service'
AVAHI_IF_UNSPEC = -1
AVAHI_PROTO_UNSPEC = -1
AVAHI_GROUP_REGISTERING = 1
AVAHI_GROUP_ESTABLISHED = 2
AVAHI_GROUP_COLLISION = 3


def clip(text, limit):
    """`text` cut to `limit` UTF-8 bytes without splitting a character."""
    return text.encode()[:limit].decode(errors='ignore')


def lan_reachable(host):
    """Whether a computer on the local network can reach a server listening on `host`."""
    try:
        return not ipaddress.ip_address(host).is_loopback
    except ValueError:
        return host != 'localhost'


def registration(name, port, phone_id):
    """The platform bridge request that registers the gateway (§2)."""
    return {'op': 'nsd-register', 'type': SERVICE_TYPE, 'name': clip(name, INSTANCE_BYTES) or 'Rungic',
            'port': port, 'txt': {'v': '1', 'id': phone_id[:16], 'name': clip(name, TXT_NAME_BYTES)}}


UNREGISTRATION = {'op': 'nsd-unregister', 'type': SERVICE_TYPE}


def txt_records(data):
    """Ordered DNS-SD TXT entries expected by LAN discovery clients."""
    txt = data['txt']
    return [f'{key}={txt[key]}' for key in ('v', 'id', 'name') if key in txt]


def avahi_command(data, executable=AVAHI_PUBLISH):
    """Command line for `avahi-publish-service` carrying `_rungic-link._tcp` and its TXT records."""
    name = data['name']
    prefix = [executable, '--'] if name.startswith('-') else [executable]
    return [*prefix, name, data['type'], str(data['port']), *txt_records(data)]


def _unsupported_nsd_error(message):
    lower = str(message).lower()
    return 'unsupported' in lower or 'unknown' in lower


class AvahiProcessPublisher:
    """Publishes `_rungic-link._tcp` through a host `avahi-publish-service` child process."""

    def __init__(self, executable):
        self.executable = executable
        self.process = None

    def start(self, data):
        self.stop()
        cmd = avahi_command(data, self.executable)
        try:
            proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                    stderr=subprocess.PIPE)
        except OSError as e:
            return 'absent', f'could not launch {self.executable} ({e.__class__.__name__})'
        self.process = proc
        if proc.poll() is not None:
            detail = self._read_error(proc)
            self.process = None
            return 'failed', detail or f'{self.executable} exited with {proc.returncode}'
        return 'registered', f'{data["name"]!r} port {data["port"]} (avahi-publish-service)'

    def alive(self):
        return self.process is not None and self.process.poll() is None

    def stop(self):
        proc = self.process
        self.process = None
        if proc is None:
            return None
        error = None
        try:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=STOP_TIMEOUT_S)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=STOP_TIMEOUT_S)
        except OSError as e:
            error = e.__class__.__name__
        finally:
            if proc.stderr is not None:
                try:
                    proc.stderr.close()
                except OSError:
                    pass
        return error

    @staticmethod
    def _read_error(proc):
        if proc.stderr is None:
            return ''
        try:
            return proc.stderr.read().decode(errors='replace').strip()
        except OSError:
            return ''
        finally:
            try:
                proc.stderr.close()
            except OSError:
                pass


class AvahiDbusPublisher:
    """Publishes `_rungic-link._tcp` directly through `org.freedesktop.Avahi` on the system D-Bus.
    Uses a private bus connection so `avahi-daemon` withdraws the entry automatically if the process exits."""

    def __init__(self, dbus_module=None):
        self._dbus = dbus_module
        self._bus = None
        self._group = None
        self._name = None

    def start(self, data):
        self.stop()
        dbus = self._dbus
        if dbus is None:
            try:
                import dbus  # type: ignore[import-not-found]
            except ImportError:
                return 'absent', 'python3-dbus is not installed'
        bus = None
        group = None
        try:
            bus = dbus.SystemBus(private=True)
            server = dbus.Interface(bus.get_object('org.freedesktop.Avahi', '/'), 'org.freedesktop.Avahi.Server')
            group_path = server.EntryGroupNew()
            group = dbus.Interface(bus.get_object('org.freedesktop.Avahi', group_path), 'org.freedesktop.Avahi.EntryGroup')
            txt = dbus.Array([dbus.Array(entry.encode('utf-8'), signature='y') for entry in txt_records(data)],
                             signature='ay')
            name = data['name']
            for _ in range(3):
                group.AddService(dbus.Int32(AVAHI_IF_UNSPEC), dbus.Int32(AVAHI_PROTO_UNSPEC), dbus.UInt32(0),
                                 name, data['type'], '', '', dbus.UInt16(data['port']), txt)
                group.Commit()
                if int(group.GetState()) != AVAHI_GROUP_COLLISION:
                    break
                name = str(server.GetAlternativeServiceName(name))
                group.Reset()
            self._bus, self._group, self._name = bus, group, name
            return 'registered', f'{name!r} port {data["port"]} (avahi-dbus)'
        except Exception as e:
            if group is not None:
                try:
                    group.Free()
                except Exception:
                    pass
            if bus is not None:
                try:
                    bus.close()
                except Exception:
                    pass
            return 'absent', f'Avahi D-Bus unavailable ({e.__class__.__name__})'

    def alive(self):
        if self._group is None:
            return False
        try:
            return int(self._group.GetState()) in (AVAHI_GROUP_REGISTERING, AVAHI_GROUP_ESTABLISHED)
        except Exception:
            return False

    def stop(self):
        group, bus = self._group, self._bus
        self._group = self._bus = self._name = None
        error = None
        if group is not None:
            for method in ('Reset', 'Free'):
                try:
                    getattr(group, method)()
                except Exception as e:
                    error = error or e.__class__.__name__
        if bus is not None:
            try:
                bus.close()
            except Exception as e:
                error = error or e.__class__.__name__
        return error


def _create_avahi_dbus_publisher():
    try:
        import dbus  # type: ignore[import-not-found]
    except ImportError:
        return None
    return AvahiDbusPublisher(dbus)


class Advertiser:
    """Keeps the gateway registered while it runs. On the phone, `request(data)` asks the platform
    bridge (`nsd-register` / `nsd-unregister`). In gateway mode (`RUNGIC_PLATFORM_SOCKET=device-backend`,
    or when the platform daemon rejects `nsd-register`), advertises through host Avahi instead."""

    def __init__(self, request=None, refresh=REFRESH_S, avahi_publish=None):
        self.request_function, self.refresh, self.avahi_publish = request, refresh, avahi_publish
        self.data, self.task, self.state = None, None, None
        self._avahi = None
        self._host_mode = False
        self._stopped = False
        self._lock = threading.Lock()

    def request(self, data):
        if self.request_function:
            return self.request_function(data)
        module = transport()
        if module is None:
            raise OSError('rungic_platform_transport is not installed')
        return module.request(data, 4)

    def _is_gateway_mode(self):
        return self._host_mode or (
            self.request_function is None and os.environ.get('RUNGIC_PLATFORM_SOCKET') == DEVICE_ONLY
        )

    def _build_host_publisher(self):
        executable = self.avahi_publish if self.avahi_publish is not None else shutil.which(AVAHI_PUBLISH)
        if executable:
            return AvahiProcessPublisher(executable)
        return _create_avahi_dbus_publisher()

    def _register_host(self):
        with self._lock:
            if self._stopped:
                return 'absent', 'stopped'
            current = self._avahi
        if current is not None and current.alive():
            return 'registered', f'{self.data["name"]!r} port {self.data["port"]}'
        if current is not None:
            with self._lock:
                if self._avahi is current:
                    self._avahi = None
            current.stop()
        publisher = self._build_host_publisher()
        if publisher is None:
            return 'absent', 'no avahi-publish-service or Avahi D-Bus; not discoverable on the local network'
        state, detail = publisher.start(self.data)
        if state == 'registered':
            with self._lock:
                if self._stopped:
                    stopped = True
                else:
                    self._avahi = publisher
                    stopped = False
            if stopped:
                publisher.stop()
                return 'absent', 'stopped'
        return state, detail

    def start(self, name, port, phone_id, host):
        if not lan_reachable(host):
            log.info('not registered for discovery: listening on %s, which the local network does not reach', host)
            return
        self._stopped = False
        self.data = registration(name, port, phone_id)
        self.task = asyncio.ensure_future(self.run())

    async def run(self):
        while True:
            await self.register()
            await asyncio.sleep(self.refresh)

    async def register(self):
        """One registration attempt; the outcome is logged when it differs from the last one."""
        if self._is_gateway_mode():
            state, detail = await asyncio.to_thread(self._register_host)
        else:
            try:
                reply = await asyncio.to_thread(self.request, self.data)
            except (OSError, ValueError) as e:
                state, detail = 'absent', f'no platform bridge ({e.__class__.__name__}); not discoverable on the local network'
            else:
                if 'error' in reply:
                    if _unsupported_nsd_error(reply['error']):
                        host_state, host_detail = await asyncio.to_thread(self._register_host)
                        if host_state == 'registered':
                            self._host_mode = True
                            state, detail = host_state, host_detail
                        else:
                            state, detail = 'refused', str(reply['error'])
                    else:
                        state, detail = 'refused', str(reply['error'])
                else:
                    state = str(reply.get('state'))
                    detail = f'{reply.get("name")!r} port {reply.get("port")}' + (
                        f' (NsdManager error {reply["code"]})' if 'code' in reply else '')
        if state != self.state:
            log.info('discovery (%s): %s %s', SERVICE_TYPE, state, detail)
        self.state = state
        return state

    async def stop(self):
        if self.task is None:
            return
        with self._lock:
            self._stopped = True
        self.task.cancel()
        await asyncio.gather(self.task, return_exceptions=True)
        self.task = None
        with self._lock:
            publisher, self._avahi = self._avahi, None
        if publisher is not None:
            err = await asyncio.to_thread(publisher.stop)
            log.info('discovery (%s): withdrawn%s', SERVICE_TYPE, f' ({err})' if err else '')
            self.state = None
            return
        if self._is_gateway_mode():
            self.state = None
            return
        try:
            reply = await asyncio.wait_for(asyncio.to_thread(self.request, UNREGISTRATION), 5)
        except (OSError, ValueError, asyncio.TimeoutError) as e:
            reply = {'error': e.__class__.__name__}
        reply = reply if isinstance(reply, dict) else {}
        log.info('discovery (%s): withdrawn%s', SERVICE_TYPE, f' ({reply["error"]})' if reply.get('error') else '')
        self.state = None
