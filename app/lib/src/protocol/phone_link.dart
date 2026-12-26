/// One paired phone, kept connected (docs/123 §2, §5) by the route the person chose and no other
/// (app/phones.dart keeps one of these for each paired phone, all connected at once):
/// a typed address as typed, a phone found on the LAN by its adverts. Reads `hello` (and stores the
/// port it reports), answers pings, reconnects when the connection ends and, on the LAN, when the
/// phone is seen again.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'connection.dart';
import 'identity.dart';
import 'models.dart';
import 'pairing.dart';
import 'race.dart';
import 'store.dart';
import 'wire.dart';

/// A phone seen on the LAN (§2: `_rungic-link._tcp`, TXT `v`, `id` = 16 hex digits, `name`).
class PhoneAdvert {
  const PhoneAdvert({required this.name, required this.idPrefix, required this.hosts, required this.port});

  final String name;
  final String idPrefix;
  final List<String> hosts;
  final int port;
}

enum LinkStatus { unpaired, connecting, online, offline }

class PhoneLink extends ChangeNotifier {
  PhoneLink({
    required this.identity,
    required this.store,
    this.adverts,
    this.timings = const LinkTimings(),
    this.headStart = const Duration(milliseconds: 300),
    this.retryDelays = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 5),
      Duration(seconds: 10),
      Duration(seconds: 30),
    ],
  });

  final LinkIdentity identity;
  final PhoneStore store;

  /// What the LAN shows now; null where nothing browses (tests, mesh-only use).
  final ValueListenable<List<PhoneAdvert>>? adverts;
  final LinkTimings timings;
  final Duration headStart;
  final List<Duration> retryDelays;

  PhoneRecord? _phone;
  LinkConnection? _control;
  Hello? _hello;
  DeviceStatus? _device;
  LinkStatus _status = LinkStatus.unpaired;
  LinkError? _lastError;
  Timer? _retry;
  int _attempt = 0;
  bool _connecting = false;
  bool _disposed = false;
  final _events = StreamController<Event>.broadcast();

  PhoneRecord? get phone => _phone;

  LinkStatus get status => _status;
  Hello? get hello => _hello;
  DeviceStatus? get device => _device;

  /// 网关模式 (docs/123 §10): the gateway's own link to the phone, from `hello` and `phone.link`; null
  /// for a gateway in the phone (G100) or one that does not say.
  GatewayLink? get gatewayLink => _gatewayLink;
  GatewayLink? _gatewayLink;

  /// The phone itself can answer: this device is connected, and in 网关模式 the gateway to the phone too.
  /// Whoever keeps something of the phone's asks for it again each time this turns true.
  bool get reachable => status == LinkStatus.online && gatewayLink?.up != false;

  /// Where the control connection is; every stream goes to the same place.
  Endpoint? get endpoint => _control?.endpoint;
  LinkError? get lastError => _lastError;
  List<String> get grants => _hello?.grants ?? _phone?.grants ?? const [];

  /// Pushed events after `hello`: `sms.received`, `sms.sent`, `call.state`, `device.status`.
  Stream<Event> get events => _events.stream;

  /// Reads its phone from [store] (app/phones.dart gives each link a store holding only its own
  /// record) and connects.
  Future<void> start() async {
    final stored = (await store.load()).firstOrNull;
    _phone = stored?.chosenOnly();
    if (_phone != null && !identical(_phone, stored)) await store.save([_phone!]);
    adverts?.addListener(_advertsChanged);
    _set(_phone == null ? LinkStatus.unpaired : LinkStatus.offline);
    connectNow();
  }

  /// Remembers a phone just paired with and connects to it.
  Future<void> adopt(Paired paired) async {
    final record = PhoneRecord(
      id: paired.phoneId,
      name: paired.name,
      addresses: [_chosen(paired.endpoint)],
      port: paired.endpoint.port,
      grants: paired.grants,
    );
    await _save(record);
    _control?.close();
    _attempt = 0;
    connectNow();
  }

  /// The address pairing went to, as the person chose it: a LAN phone found by its advert, or
  /// what was typed (its port only when one was typed).
  static PhoneAddress _chosen(Endpoint endpoint) => PhoneAddress(
    endpoint.host,
    endpoint.route,
    port: endpoint.route == LinkRoute.lan || endpoint.port == defaultPort ? null : endpoint.port,
  );

  /// The person chose another way to reach the phone (设置): from now on only [address] (§2).
  Future<void> setAddress(PhoneAddress address) async {
    final phone = _phone;
    if (phone == null) return;
    await _save(phone.copyWith(addresses: [address]));
    final control = _control;
    _control = null;
    _hello = null;
    control?.close();
    _attempt = 0;
    _retry?.cancel();
    _set(LinkStatus.connecting);       // a connection under way to the old address is dropped, then this
    connectNow();
  }

  /// Removes the phone here, and tells it to forget this computer if it is online (§4).
  Future<void> forget() async {
    final control = _control;
    _control = null;
    _retry?.cancel();
    _phone = null;
    _hello = null;
    _device = null;
    _gatewayLink = null;
    await store.save(const []);
    await control?.sendAndClose({'op': 'peer.forget'});
    _set(LinkStatus.unpaired);
  }

  /// This phone's adverts on the LAN now (设置 offers 改用局域网 with them).
  List<PhoneAdvert> get seenOnLan {
    final phone = _phone;
    if (phone == null) return const [];
    return [for (final advert in adverts?.value ?? const <PhoneAdvert>[]) if (advert.idPrefix == phone.idPrefix) advert];
  }

  /// Where to connect (§2), only by the chosen route: a typed address as typed; a LAN phone where
  /// its adverts are now (matched by id), else where it was last seen on the LAN.
  List<Endpoint> candidates() {
    final phone = _phone;
    final address = phone?.addresses.firstOrNull;
    if (phone == null || address == null) return const [];
    if (address.route != LinkRoute.lan) {
      return [Endpoint(address.host, address.port ?? phone.portOrDefault, route: address.route)];
    }
    final advertised = <Endpoint>{
      for (final advert in seenOnLan)
        for (final host in advert.hosts) Endpoint(host, advert.port, route: LinkRoute.lan),
    };
    return advertised.isNotEmpty ? advertised.toList() : [Endpoint(address.host, phone.portOrDefault, route: LinkRoute.lan)];
  }

  Future<Map<String, Object?>> request(String op, [Map<String, Object?> params = const {}]) {
    final control = _control;
    if (control == null || _status != LinkStatus.online) {
      return Future.error(const LinkError('unavailable', '手机不在线'));
    }
    return control.request(op, params);
  }

  /// Measures control-link round-trip time using `ping`/`pong`. Returns immediately after one fast
  /// probe (`<= fastThreshold`), otherwise takes up to [samples] probes and returns the minimum so
  /// a single jitter spike does not misclassify a fast direct path. Returns [timeout] when an open
  /// control connection times out (proving latency exceeds [timeout]), or null when disconnected.
  Future<Duration?> measureRtt({
    int samples = 3,
    Duration fastThreshold = const Duration(milliseconds: 20),
    Duration timeout = const Duration(milliseconds: 400),
  }) async {
    final control = _control;
    if (control == null || _status != LinkStatus.online || samples <= 0) return null;
    Duration? best;
    var timedOut = false;
    for (var i = 0; i < samples; i++) {
      final sample = await control.ping(timeout: timeout);
      if (sample == null) {
        if (control.isOpen) timedOut = true;
        break;
      }
      if (best == null || sample < best) best = sample;
      if (best <= fastThreshold) break;
    }
    return best ?? (timedOut ? timeout : null);
  }

  /// An `rl-audio/1` or `rl-rdp/1` stream to the phone the control connection reached.
  Future<RawLink> openStream(String alpn, Map<String, Object?> header) async {
    final endpoint = this.endpoint;
    final phone = _phone;
    if (endpoint == null || phone == null) throw const LinkError('unavailable', '手机不在线');
    final connection = await LinkConnection.open(endpoint, alpn, identity, phoneId: phone.id, timings: timings);
    try {
      return await connection.startStream(header);
    } catch (_) {
      connection.close();
      rethrow;
    }
  }

  /// Tries now rather than at the next retry.
  void connectNow() {
    if (_phone == null || _connecting || _disposed || _status == LinkStatus.online) return;
    _retry?.cancel();
    unawaited(_connect());
  }

  Future<void> _connect() async {
    final phone = _phone!;
    _connecting = true;
    _set(LinkStatus.connecting);
    LinkConnection? opened;
    try {
      final control = await race<LinkConnection>(
        candidates(),
        (endpoint) => LinkConnection.open(endpoint, Alpn.control, identity, phoneId: phone.id, timings: timings),
        headStart: headStart,
        discard: (late) => late.close(),
      );
      opened = control;
      final hello = Completer<Hello>();
      control.events.listen((event) {
        if (hello.isCompleted) {
          _onEvent(event);
        } else if (event.name == 'hello') {
          hello.complete(Hello.fromJson(event.body));
        } else {
          hello.completeError(LinkError('invalid', 'expected hello, got ${event.name}'));
        }
      });
      // §3: a phone that does not trust this computer's certificate (it removed the pairing) ends
      // the connection in the handshake; TLS 1.3 lets the computer through its own side first, so
      // here it is the right phone closing before a word. Said as the gateway's not_paired.
      unawaited(control.done.then((error) {
        if (!hello.isCompleted) hello.completeError(error ?? const LinkError('not_paired', 'closed before hello'));
      }));
      final greeting = await hello.future.timeout(timings.connect);
      if (!identical(_phone, phone)) {
        control.close();                                // forgotten or re-paired meanwhile
        return;
      }
      _control = control;
      _hello = greeting;
      _device = greeting.device;
      _gatewayLink = greeting.gatewayLink;
      _lastError = null;
      _attempt = 0;
      await _save(_updated(phone, greeting, control.endpoint));
      _set(LinkStatus.online);
      unawaited(control.done.then((error) => _lost(control, error)));
    } on Object catch (error) {
      opened?.close();
      _lastError = error is LinkError ? error : LinkError('unavailable', '$error');
      if (identical(_phone, phone)) {
        _set(LinkStatus.offline);
        _scheduleRetry();
      }
    } finally {
      _connecting = false;
    }
    if (_status == LinkStatus.connecting) connectNow();      // abandoned: re-paired meanwhile
  }

  /// The record after a `hello` on [endpoint]: the reported port (§5); a LAN phone's address where
  /// it was reached. A typed address stays as typed.
  PhoneRecord _updated(PhoneRecord phone, Hello hello, Endpoint endpoint) {
    final next = phone.copyWith(port: hello.port, grants: hello.grants, name: hello.name.isEmpty ? null : hello.name);
    final lan = endpoint.route == LinkRoute.lan && next.addresses.firstOrNull?.route == LinkRoute.lan;
    return lan ? next.copyWith(addresses: [PhoneAddress(endpoint.host, LinkRoute.lan)]) : next;
  }

  void _lost(LinkConnection control, LinkError? error) {
    if (!identical(_control, control)) return;
    _control = null;
    _lastError = error;
    if (_phone == null || _disposed) return;
    _set(LinkStatus.offline);
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_disposed) return;
    final delay = retryDelays[_attempt.clamp(0, retryDelays.length - 1)];
    _attempt++;
    _retry?.cancel();
    _retry = Timer(delay, connectNow);
  }

  /// The LAN changed: a LAN phone is tried again; a typed address does not care.
  void _advertsChanged() {
    if (_status == LinkStatus.offline && _phone?.addresses.firstOrNull?.route == LinkRoute.lan) connectNow();
  }

  void _onEvent(Event event) {
    if (event.name == 'device.status' && event.body['device'] is Map<String, Object?>) {
      _device = DeviceStatus.fromJson(event.body['device'] as Map<String, Object?>);
      notifyListeners();
    }
    if (event.name == 'phone.link') {
      _gatewayLink = GatewayLink.fromJson(event.body);
      notifyListeners();
    }
    _events.add(event);
  }

  Future<void> _save(PhoneRecord record) async {
    _phone = record;
    await store.save([record]);
    if (!_disposed) notifyListeners();
  }

  void _set(LinkStatus status) {
    _status = status;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _retry?.cancel();
    adverts?.removeListener(_advertsChanged);
    _control?.close();
    _events.close();
    super.dispose();
  }
}
