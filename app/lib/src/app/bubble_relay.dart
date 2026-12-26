// SPDX-License-Identifier: MIT
/// A conversation in an Android bubble (docs/123 “Android：对话泡泡”) runs on a Flutter engine of its
/// own, which has no link to any phone. The two ends of what it uses instead, over the native half
/// (android/…/Bubbles.kt) on `rungic_link/bubble`:
///
/// - [BubbleHost], in the app's own engine: tells the phones and each text that comes or goes, and
///   carries out what a bubble asks a phone on that phone's one link.
/// - [RelayedLink], in the bubble's: a [PhoneLink] that asks the host, so SmsCenter and the SMS page
///   work on it as they do in the app.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../platform/native.dart';
import '../protocol/identity.dart';
import '../protocol/models.dart';
import '../protocol/phone_link.dart';
import '../protocol/store.dart';
import '../protocol/wire.dart';
import 'call_center.dart';
import 'phones.dart';
import 'sms_center.dart';

const bubbleChannel = MethodChannel('rungic_link/bubble');

/// For the host itself, never sent to a phone: connect now rather than at the next retry.
const connectOp = 'connectNow';

/// The app's end. Lives as long as the app.
class BubbleHost {
  /// [ground]: the colour (ARGB) under the initials in a phone's conversations' round pictures.
  /// Made once the phones are loaded: the native half forgets the conversations of phones not told.
  BubbleHost(this.phones, {required this.ground}) {
    bubbleChannel.setMethodCallHandler(_call);
    phones.addListener(_tell);
    phones.activity.addListener(_tell);
    _tell();
  }

  final Phones phones;
  final int Function(PhoneSession session) ground;
  final _texts = <PhoneSession, StreamSubscription<Event>>{};
  String? _told;

  void _tell() {
    final sessions = phones.sessions;
    _texts.removeWhere((session, events) {
      final gone = !sessions.contains(session);
      if (gone) unawaited(events.cancel());
      return gone;
    });
    for (final session in sessions) {
      _texts[session] ??= session.link.events.where((e) => e.name == 'sms.received' || e.name == 'sms.sent').listen((event) =>
          _send('event', {'phone': session.id, 'event': jsonEncode({...event.body, 'event': event.name})}));
    }
    final state = jsonEncode({'phones': [for (final s in sessions) _state(s)]});
    final grounds = [for (final s in sessions) {'id': s.id, 'ground': ground(s)}];
    if (_told == (_told = '$state$grounds')) return;
    _send('state', {'state': state, 'phones': grounds});
  }

  Map<String, Object?> _state(PhoneSession session) => {
    'record': session.link.phone!.toJson(),
    'color': phones.colorOf(session),
    'online': session.link.status == LinkStatus.online,
    'reachable': session.link.reachable,
    'sms': session.link.grants.contains('sms'),
    'sims': [for (final sim in session.link.device?.sims ?? const <Sim>[]) sim.toJson()],
    'accounts': [for (final a in session.calls.accounts) {'id': a.id, 'label': a.label}],
  };

  static void _send(String method, Object arguments) => unawaited(bubbleChannel.invokeMethod<void>(method, arguments));

  Future<String?> _call(MethodCall call) async {
    if (call.method != 'request') throw MissingPluginException(call.method);
    final asked = jsonDecode(call.arguments as String) as Map<String, Object?>;
    final session = phones.byId(asked['phone'] as String?);
    if (session == null) throw PlatformException(code: 'unavailable', message: '这台手机已经移除');
    final op = asked['op'] as String;
    final params = asked['params'] as Map<String, Object?>;
    if (op == connectOp) {
      session.link.connectNow();
      return '{}';
    }
    if (!session.link.reachable) {
      if (_kept(session, op, params) case final kept?) return jsonEncode(kept);
    }
    try {
      final reply = await session.link.request(op, params);
      if (op == 'sms.send') {
        // A use of its phone and SIM, as a reply in Link is (SmsPage).
        final sim = session.calls.accounts.where((a) => a.subscription == params['subscription']).firstOrNull;
        unawaited(phones.used(PhoneUse.sms, PhoneRoute(session.id!, sim?.id)));
      }
      if (op == 'sms.send' || op == 'sms.read') unawaited(session.sms.refresh());      // Link's own pages follow
      return jsonEncode(reply);
    } on LinkError catch (e) {
      throw PlatformException(code: e.code, message: e.message);
    }
  }

  /// While the phone cannot be reached: what the app has of it, as its own pages show then. Nothing
  /// is unread in it, as nothing can be marked read now; back online the bubble asks again.
  static Map<String, Object?>? _kept(PhoneSession session, String op, Map<String, Object?> params) {
    final sms = session.sms;
    switch (op) {
      case 'sms.threads':
        return {'threads': [for (final t in sms.threads) t.toJson()]};
      case 'sms.list':
        final address = params['address'];
        final last = sms.threads.where((t) => t.address == address).firstOrNull?.last;
        final messages = sms.conversations[address] ?? [?last];
        return messages.isEmpty ? null : {'messages': [for (final m in messages) {...m.toJson(), 'read': true}]};
      default:
        return null;
    }
  }
}

/// A phone's link as a bubble has it: what the host last told of it, and requests through the host.
class RelayedLink extends PhoneLink {
  RelayedLink(this._state)
    : super(identity: const LinkIdentity(certificatePem: '', privateKeyPem: ''), store: PhoneStore(File('')));

  Map<String, Object?> _state;
  final _texts = StreamController<Event>.broadcast();

  void update(Map<String, Object?> state) {
    if (jsonEncode(state) == jsonEncode(_state)) return;
    _state = state;
    notifyListeners();
  }

  /// A text came or went on this phone.
  void deliver(Event event) => _texts.add(event);

  @override
  late final PhoneRecord phone = PhoneRecord.fromJson(_state['record']! as Map<String, Object?>);

  @override
  LinkStatus get status => _state['online'] == true ? LinkStatus.online : LinkStatus.offline;

  @override
  bool get reachable => _state['reachable'] == true;

  @override
  List<String> get grants => [if (_state['sms'] == true) 'sms'];

  @override
  DeviceStatus get device => DeviceStatus.fromJson({'sims': _state['sims']});

  List<VoiceAccount> get accounts =>
      [for (final a in _state['accounts']! as List) VoiceAccount.fromJson(a as Map<String, Object?>)];

  @override
  Stream<Event> get events => _texts.stream;

  @override
  Future<Map<String, Object?>> request(String op, [Map<String, Object?> params = const {}]) async {
    try {
      final reply = await bubbleChannel.invokeMethod<String>('request', jsonEncode({'phone': phone.id, 'op': op, 'params': params}));
      return jsonDecode(reply!) as Map<String, Object?>;
    } on PlatformException catch (e) {
      throw LinkError(e.code, e.message ?? '');
    } on MissingPluginException {
      throw const LinkError('unavailable', 'Rungic Link 还没有准备好');
    }
  }

  /// The app's own link tries now.
  @override
  void connectNow() => unawaited(request(connectOp).then((_) {}, onError: (Object _) {}));

  @override
  void dispose() {
    unawaited(_texts.close());
    super.dispose();
  }
}

/// The native half as a bubble's centres use it: the app's own engine notifies, not this one.
class _BubbleNative extends NativeBridge {
  @override
  Future<void> notify({required String id, required String kind, required String title, required String body,
                       Map<String, String> info = const {}, DateTime? at}) async {}

  @override
  Future<void> readOnPhone(String phone, Map<String, DateTime> upTo) async {}
}

/// The phones in a bubble, over [RelayedLink]s.
class RelayedPhones {
  RelayedPhones(String state) : this._(_read(state));

  RelayedPhones._(List<Map<String, Object?>> states) {
    final sessions = [
      for (final state in states)
        if (RelayedLink(state) case final link)
          PhoneSession(link: link, sms: SmsCenter(link, native), calls: CallCenter(link, native)..accounts = link.accounts),
    ];
    phones = Phones.fixed(sessions, colors: {for (final s in states) _id(s): s['color']! as String});
  }

  final NativeBridge native = _BubbleNative();
  late final Phones phones;

  static List<Map<String, Object?>> _read(String state) =>
      ((jsonDecode(state) as Map<String, Object?>)['phones']! as List).cast<Map<String, Object?>>();

  static String _id(Map<String, Object?> state) => (state['record']! as Map<String, Object?>)['id']! as String;

  /// The host told the phones again. False when they are others than these: made anew then.
  bool update(String state) {
    final states = _read(state);
    final sessions = phones.sessions;
    if (states.length != sessions.length || Iterable.generate(states.length).any((i) => _id(states[i]) != sessions[i].id)) return false;
    for (final (i, now) in states.indexed) {
      final link = sessions[i].link as RelayedLink..update(now);
      sessions[i].calls.accounts = link.accounts;
    }
    return true;
  }

  void deliver(String phone, String event) {
    final body = jsonDecode(event) as Map<String, Object?>;
    (phones.byId(phone)?.link as RelayedLink?)?.deliver(Event(body['event']! as String, body));
  }

  void dispose() => phones.dispose();
}
