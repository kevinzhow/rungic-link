// SPDX-License-Identifier: MIT
// Android's bubbles (docs/123 “Android：对话泡泡”): the page in a bubble is the SMS page's one
// conversation on an engine without a link, and what it asks goes through the app's own engine
// (app/bubble_relay.dart). Which texts share a notification is the native half's (ConversationTest).

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/bubble_relay.dart';
import 'package:rungic_link_desktop/src/app/sms_center.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/platform/native.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';
import 'package:rungic_link_desktop/src/ui/bubble_page.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'capabilities_test.dart' show settle;
import 'support/fake_services.dart';
import 'support/two_phones.dart';

final _now = DateTime(2026, 12, 26, 12);

/// Presses on notifications, from [actions].
class _Actions extends QuietNative {
  final actions = StreamController<NotificationAction>.broadcast();

  @override
  Stream<NotificationAction> get notificationActions => actions.stream;
}

/// What Dart sends on the bubbles' channel, answered by [answer].
List<(String, Object?)> _record([FutureOr<Object?> Function(String method, Object? arguments)? answer]) {
  final sent = <(String, Object?)>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(bubbleChannel, (call) async {
    sent.add((call.method, call.arguments));
    return answer?.call(call.method, call.arguments);
  });
  addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(bubbleChannel, null));
  return sent;
}

/// The native half calls Dart.
Future<Object?> _fromNative(String method, Object? arguments) async {
  const codec = StandardMethodCodec();
  final reply = Completer<ByteData?>();
  unawaited(TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(bubbleChannel.name, codec.encodeMethodCall(MethodCall(method, arguments)), reply.complete));
  return codec.decodeEnvelope((await reply.future)!);
}

String _asked(String phone, String op, [Map<String, Object?> params = const {}]) => jsonEncode({'phone': phone, 'op': op, 'params': params});

Map<String, Object?> _stateOf(List<(String, Object?)> sent) =>
    jsonDecode((sent.lastWhere((c) => c.$1 == 'state').$2! as Map)['state'] as String) as Map<String, Object?>;

/// The page's one field (the texts themselves are selectable, EditableTexts too).
final _composer = find.descendant(of: find.byType(RField), matching: find.byType(EditableText));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the app’s end', () {
    late TwoPhones two;
    late List<(String, Object?)> sent;

    setUp(() async {
      two = twoPhones(capabilities: LinkCapabilities.android, now: _now);
      await loadBoth(two);
      sent = _record();
      BubbleHost(two.services.phones, ground: (s) => bubbleGround(two.services.phones, s));
      await settle();
    });

    // covers: desktop.rungic-link-android-client/E8
    test('tells the phones, each with its colour, and again only when they change', () async {
      final states = sent.where((c) => c.$1 == 'state').toList();
      expect(states, hasLength(1));
      final phones = (states.single.$2! as Map)['phones'] as List;
      expect([for (final p in phones) (p as Map)['id']], [idG100, idPixel]);
      expect({for (final p in phones) (p as Map)['ground']}, hasLength(2), reason: 'two phones are told apart by colour');
      final told = (_stateOf(sent)['phones']! as List).cast<Map<String, Object?>>();
      expect([for (final p in told) (p['online'], p['sms'], (p['sims']! as List).length)], [(true, true, 2), (true, true, 1)]);

      two.g100.setStatus(LinkStatus.online);
      await settle();
      expect(sent.where((c) => c.$1 == 'state'), hasLength(1));
      two.g100.setStatus(LinkStatus.offline);
      await settle();
      expect(((_stateOf(sent)['phones']! as List).first as Map)['online'], false);
    });

    // covers: desktop.rungic-link-android-client/E8
    test('one phone: Link’s own dark ground', () {
      final one = fakeServices(capabilities: LinkCapabilities.android);
      expect(bubbleGround(one.phones, one.phones.sessions.single), 0xFF232629);
    });

    // covers: desktop.rungic-link-android-client/E8
    test('a text that comes goes to the bubbles with its phone', () async {
      two.pixel.emit(Event('sms.received', {'message': text(_now, 40, mumNumber, '到了吗', 0)}));
      await settle();
      final event = sent.lastWhere((c) => c.$1 == 'event').$2! as Map;
      expect(event['phone'], idPixel);
      expect(jsonDecode(event['event'] as String), allOf(containsPair('event', 'sms.received'), containsPair('message', containsPair('text', '到了吗'))));
    });

    // covers: desktop.rungic-link-android-client/E8
    test('a bubble’s reply goes out on its own phone’s link, once, and that phone is the last used', () async {
      await _fromNative('request', _asked(idPixel, 'sms.send', {'to': mumNumber, 'text': '回', 'subscription': 2}));
      await settle();
      expect(two.pixel.requests.where((r) => r.$1 == 'sms.send').single.$2, {'to': mumNumber, 'text': '回', 'subscription': 2});
      expect(two.g100.requests.where((r) => r.$1 == 'sms.send'), isEmpty);
    });

    // covers: desktop.rungic-link-android-client/E8
    test('an unreachable phone: its kept texts, all read, but nothing is sent', () async {
      await two.b.sms.open(mumNumber);
      two.pixel.setStatus(LinkStatus.offline);
      final list = jsonDecode(await _fromNative('request', _asked(idPixel, 'sms.list', {'address': mumNumber})) as String) as Map;
      expect([for (final m in list['messages'] as List) (m as Map)['read']], everyElement(isTrue));
      expect([for (final m in list['messages'] as List) (m as Map)['text']], contains('晚上回来吃饭吗？'));
      final threads = jsonDecode(await _fromNative('request', _asked(idPixel, 'sms.threads')) as String) as Map;
      expect(threads['threads'], hasLength(3));
      await expectLater(_fromNative('request', _asked(idPixel, 'sms.send', {'to': mumNumber, 'text': '回'})),
          throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'unavailable')));
      await expectLater(_fromNative('request', _asked('gone', 'sms.threads')), throwsA(isA<PlatformException>()));

      // 重试 in the bubble: the app's own link tries now, and the phone is asked nothing.
      final before = two.pixel.requests.length;
      await _fromNative('request', _asked(idPixel, connectOp));
      expect((two.pixel.connectsAsked, two.g100.connectsAsked, two.pixel.requests.length), (1, 0, before));
    });
  });

  group('the bubble', () {
    late TwoPhones two;
    late List<(String, Object?)> sent;
    late String state;

    /// What was asked of [phone] about a conversation (the page also reads each phone's list).
    List<String> ofConversations(FakeLink phone) => [for (final (op, _) in phone.requests) if (op != 'sms.threads') op];

    /// Shows [address] on [phone]; its requests reach the fake phones as the host would carry them.
    Future<void> open(WidgetTester tester, String phone, String address, {bool ready = true, bool away = false}) async {
      tester.view.physicalSize = const Size(360, 560);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      two = twoPhones(capabilities: LinkCapabilities.android, now: _now);
      final pixel = two.pixel.answer!;
      two.pixel.answer = (op, params) => op == 'sms.list' && params['address'] == friendNumber
          ? {'messages': [text(_now, 60, friendNumber, 'Pixel 上的同一个号码', 5, sub: 2)]}
          : pixel(op, params);
      await tester.runAsync(() => loadBoth(two));
      final told = _record();
      BubbleHost(two.services.phones, ground: (_) => 0);
      await tester.runAsync(settle);
      state = (told.lastWhere((c) => c.$1 == 'state').$2! as Map)['state'] as String;
      two.g100.requests.clear();
      two.pixel.requests.clear();
      final first = away
          ? state.replaceAll('"online":true', '"online":false').replaceAll('"reachable":true', '"reachable":false')
          : state;
      if (away) two.pixel.statusNow = LinkStatus.offline;
      sent = _record((method, arguments) async {
        switch (method) {
          case 'ready':
            return {'phone': phone, 'address': address, 'state': ready ? first : null};
          case 'request':
            final asked = jsonDecode(arguments! as String) as Map<String, Object?>;
            if (asked['op'] == connectOp) return '{}';
            final link = asked['phone'] == idPixel ? two.pixel : two.g100;
            try {
              return jsonEncode(await link.request(asked['op']! as String, asked['params']! as Map<String, Object?>));
            } on LinkError catch (e) {
              throw PlatformException(code: e.code, message: e.message);
            }
        }
        return null;
      });
      await tester.pumpWidget(BubbleApp(clock: () => _now));
      await tester.runAsync(settle);
      // Not until settled: while it waits a spinner turns.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    // The clock and link timers of what is on view end with it.
    Future<void> end(WidgetTester tester) async {
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('shows its conversation and the composer, nothing else of Link, and says it is read', (tester) async {
      await open(tester, idPixel, mumNumber);
      expect(find.text('妈妈'), findsOneWidget);
      expect(find.text('周末回来吗？'), findsOneWidget);
      expect(find.text('知道了，你们也是'), findsOneWidget);
      expect(_composer, findsOneWidget);
      expect(find.byKey(const ValueKey('sms-list')), findsNothing);
      for (final other in ['同事', '电话', '远程桌面', '设置', '返回']) {
        expect(find.text(other), findsNothing, reason: other);
      }
      expect(sent.where((c) => c.$1 == 'read'), hasLength(1));
      await end(tester);
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('the same number on the other phone is the other phone’s conversation', (tester) async {
      await open(tester, idG100, friendNumber);
      expect(find.text('下班一起吃饭？'), findsOneWidget);
      expect(find.text('Pixel 上的同一个号码'), findsNothing);
      expect(ofConversations(two.pixel), isEmpty);
      await end(tester);
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('sends on its phone; a text that comes meanwhile shows, and is read', (tester) async {
      await open(tester, idPixel, mumNumber);
      await tester.enterText(_composer, '马上到');
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('发送'));
      await tester.runAsync(settle);
      await tester.pumpAndSettle();
      expect(two.pixel.requests.where((r) => r.$1 == 'sms.send').single.$2, containsPair('text', '马上到'));
      expect(ofConversations(two.g100), isEmpty);

      // The phone writes the number another way; a text for someone else changes nothing here.
      two.pixel.requests.clear();
      final answer = two.pixel.answer!;
      final came = text(_now, 41, mumNumber, '门没锁', 0, sub: 2, read: false, contact: '妈妈');
      two.pixel.answer = (op, params) => op == 'sms.list' && params['address'] == mumNumber
          ? {'messages': [...answer(op, params)!['messages']! as List, came]}
          : answer(op, params);
      await tester.runAsync(() async {
        await _fromNative('event', {'phone': idPixel, 'event': jsonEncode({'event': 'sms.received', 'message': text(_now, 42, colleagueNumber, '开会了', 0)})});
        await settle();
      });
      expect(two.pixel.requests.where((r) => r.$1 == 'sms.read'), isEmpty);
      await tester.runAsync(() async {
        await _fromNative('event', {'phone': idPixel, 'event': jsonEncode({'event': 'sms.received', 'message': {...came, 'address': '13800000000'}})});
        await settle();
      });
      await tester.pumpAndSettle();
      expect(find.text('门没锁'), findsOneWidget);
      expect(find.text('开会了'), findsNothing);
      expect(two.pixel.requests.where((r) => r.$1 == 'sms.read').first.$2, {'ids': [41]});
      expect(sent.where((c) => c.$1 == 'read'), hasLength(2));
      await end(tester);
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('collapsed, a new text stays unread until the bubble is opened again', (tester) async {
      await open(tester, idPixel, mumNumber);
      final states = tester.binding;
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        states.handleAppLifecycleStateChanged(s);
      }
      two.pixel.requests.clear();
      final answer = two.pixel.answer!;
      final came = text(_now, 41, mumNumber, '人呢', 0, sub: 2, read: false, contact: '妈妈');
      two.pixel.answer = (op, params) => op == 'sms.list' && params['address'] == mumNumber
          ? {'messages': [...answer(op, params)!['messages']! as List, came]}
          : answer(op, params);
      await tester.runAsync(() async {
        await _fromNative('event', {'phone': idPixel, 'event': jsonEncode({'event': 'sms.received', 'message': came})});
        await settle();
      });
      expect(two.pixel.requests.where((r) => r.$1 == 'sms.read'), isEmpty);
      expect(sent.where((c) => c.$1 == 'read'), hasLength(1));
      for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        states.handleAppLifecycleStateChanged(s);
      }
      await tester.runAsync(settle);
      await tester.pumpAndSettle();
      expect(two.pixel.requests.where((r) => r.$1 == 'sms.read'), isNotEmpty);
      expect(sent.where((c) => c.$1 == 'read'), hasLength(2));
      await end(tester);
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('opened while its phone is away: says so, tries at once and on 重试, and shows the texts when it is back', (tester) async {
      await open(tester, idPixel, mumNumber, away: true);
      Iterable<Object?> tries() => sent.where((c) => c.$1 == 'request' && (jsonDecode(c.$2! as String) as Map)['op'] == connectOp);
      expect(find.textContaining('Pixel 9 离线：'), findsOneWidget);
      expect(tries(), hasLength(1));
      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(tries(), hasLength(2));
      expect(sent.where((c) => c.$1 == 'read'), isEmpty);

      two.pixel.statusNow = LinkStatus.online;
      await tester.runAsync(() async {
        await _fromNative('state', state);
        await settle();
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('离线'), findsNothing);
      expect(find.text('周末回来吗？'), findsOneWidget);
      expect(sent.where((c) => c.$1 == 'read'), hasLength(1));
      await end(tester);
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('opened before the app itself is up: waits, then shows; gone, it keeps nothing', (tester) async {
      await open(tester, idPixel, mumNumber, ready: false);
      expect(find.text('正在读取…'), findsOneWidget);
      await tester.runAsync(() async {
        await _fromNative('state', state);
        await settle();
      });
      await tester.pumpAndSettle();
      expect(find.text('周末回来吗？'), findsOneWidget);

      await tester.runAsync(() => _fromNative('show', null));
      await tester.pumpAndSettle();
      expect(find.byType(BubbleConversation), findsNothing);
      expect(find.textContaining('妈妈'), findsNothing);

      // The same engine, another conversation.
      await tester.runAsync(() async {
        await _fromNative('show', {'phone': idG100, 'address': friendNumber, 'state': state});
        await settle();
      });
      await tester.pumpAndSettle();
      expect(find.text('去，我六点半下班。'), findsOneWidget);
      expect(find.text('周末回来吗？'), findsNothing);

      // Its phone was removed in Link.
      final left = jsonDecode(state) as Map<String, Object?>;
      await tester.runAsync(() async {
        await _fromNative('state', jsonEncode({'phones': [(left['phones']! as List).last]}));
        await settle();
      });
      await tester.pumpAndSettle();
      expect(find.text('这台手机已经移除'), findsOneWidget);
      expect(find.byType(RField), findsNothing);
      await end(tester);
    });

    // Release build on the emulator, 2026-12-26: the reused engine showed “选一个会话” for the same
    // conversation, as an engine without a window draws no frame between the two `show`s.
    // covers: desktop.rungic-link-android-client/E8
    testWidgets('dismissed and the same conversation opened again, with no frame between, it shows it', (tester) async {
      await open(tester, idPixel, mumNumber);
      await tester.runAsync(() async {
        await _fromNative('show', null);
        await _fromNative('show', {'phone': idPixel, 'address': mumNumber, 'state': state});
        await settle();
      });
      await tester.pump();
      await tester.runAsync(settle);
      await tester.pumpAndSettle();
      expect(find.text('选一个会话，或写一条新短信'), findsNothing);
      expect(find.text('周末回来吗？'), findsOneWidget);
      expect(sent.where((c) => c.$1 == 'read'), hasLength(2));
      await end(tester);
    });
  });

  // covers: desktop.rungic-link-android-client/E8
  test('once the list says a conversation is read, its notification is told to go', () async {
    final read = <Object?>[];
    final link = FakeLink(identity: testIdentity())..answer = g100Answers(_now);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('rungic_link/native'), (call) async {
      if (call.method == 'readOnPhone') read.add(call.arguments);
      return null;
    });
    final sms = SmsCenter(link, NativeBridge());
    addTearDown(sms.dispose);
    await sms.refresh();
    await settle();
    final told = read.single! as Map;
    expect(told['phone'], link.phone!.id);
    final upTo = told['upTo'] as Map;
    expect(upTo.keys, unorderedEquals(['95555', friendNumber, '10086']), reason: '95338 still has one unread');
    expect(upTo['95555'], _now.subtract(const Duration(minutes: 38)).millisecondsSinceEpoch);

    // Not when the list could not be read.
    link.answer = (op, params) => throw const LinkError('unavailable', '手机不在线');
    await sms.refresh();
    await settle();
    expect(read, hasLength(1));
  });

  // covers: desktop.rungic-link-android-client/E8
  test('回复 pressed on a notification before the phone is reached waits for it, then goes out once', () async {
    final native = _Actions();
    final link = FakeLink(identity: testIdentity(), statusNow: LinkStatus.connecting)..answer = g100Answers(_now);
    final sms = SmsCenter(link, native);
    addTearDown(sms.dispose);
    native.actions.add(NotificationAction(id: 'sms', action: 'reply', text: '马上', info: {'phone': link.phone!.id, 'address': friendNumber}));
    await settle();
    expect(link.requests, isEmpty);
    link.setStatus(LinkStatus.online);
    await settle();
    expect(link.requests.where((r) => r.$1 == 'sms.send').single.$2, {'to': friendNumber, 'text': '马上'});
  });
}
