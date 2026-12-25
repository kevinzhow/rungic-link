// SPDX-License-Identifier: MIT
// The floating window over other apps on Android (docs/123 “Android：悬浮窗”): what its own Flutter
// engine draws and answers (lib/src/ui/float_window.dart), and what the app tells the native half
// for it. What is shown when is decided in Kotlin (OverlayPlan.kt, OverlayPlanTest.kt).

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/background_care.dart';
import 'package:rungic_link_desktop/src/app/floating_window.dart';
import 'package:rungic_link_desktop/src/app/sms_center.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/platform/native.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/float_window.dart';
import 'package:rungic_link_desktop/src/ui/settings_page.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'capabilities_test.dart' show recordNativeCalls;
import 'support/fake_services.dart';
import 'support/two_phones.dart';

final _now = DateTime(2026, 12, 25, 22, 41);
const _widest = 390.0;

Map<String, Object?> _text({int more = 0}) => {
  'kind': 'text', 'id': 'sms-1', 'from': friendNumber.replaceAll(' ', ''), 'body': '我到楼下了，你下来的时候把那本书带上，别忘了。',
  'at': _now.millisecondsSinceEpoch, 'more': more, 'phone': 'G100', 'color': 'indigo', 'side': 'right', 'maxWidth': _widest,
};
Map<String, Object?> _pill([String side = 'right']) => {'kind': 'pill', 'count': 3, 'side': side, 'maxWidth': _widest};
Map<String, Object?> get _ringing => {
  // As the phone gave it; the card spaces it.
  'kind': 'ringing', 'id': 'call-1', 'name': friendNumber.replaceAll(' ', ''), 'phone': 'G100', 'color': 'indigo', 'side': 'right', 'maxWidth': _widest,
};
Map<String, Object?> _call({String state = 'active', bool since = true}) => {
  'kind': 'call', 'id': '1', 'name': friendNumber, 'state': state, 'side': 'right', 'maxWidth': _widest,
  'since': since ? _now.subtract(const Duration(minutes: 4, seconds: 12)).millisecondsSinceEpoch : null,
};

/// The native half of the window: answers `ready` with [content] and gives the window the size asked for.
List<(String, Map<Object?, Object?>?)> _nativeHalf(WidgetTester tester, Map<String, Object?> content, {double ratio = 2}) {
  final told = <(String, Map<Object?, Object?>?)>[];
  tester.view.devicePixelRatio = ratio;
  tester.view.physicalSize = Size(_widest * ratio, 160 * ratio);
  addTearDown(tester.view.reset);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(floatChannel, (call) async {
    final args = call.arguments as Map?;
    told.add((call.method, args));
    if (call.method == 'size') tester.view.physicalSize = Size((args!['width'] as int).toDouble(), (args['height'] as int).toDouble());
    return call.method == 'ready' ? content : null;
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(floatChannel, null));
  return told;
}

Future<void> _show(WidgetTester tester, Map<String, Object?>? content) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      floatChannel.name, const StandardMethodCodec().encodeMethodCall(MethodCall('show', content)), (_) {});
  await _frames(tester);
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<void> _window(WidgetTester tester) async {
  await tester.pumpWidget(FloatWindow(clock: () => _now));
  await _frames(tester);
}

Iterable<String> _presses(List<(String, Map<Object?, Object?>?)> told) =>
    told.where((c) => c.$1 == 'press').map((c) => '${c.$2!['what']} ${c.$2!['id'] ?? '-'}');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('what the window draws', () {
    // covers: desktop.rungic-link-android-client/E8
    testWidgets('a text: its phone, when, who and what; tap, close', (tester) async {
      final told = _nativeHalf(tester, _text());
      await _window(tester);
      for (final said in ['G100', '刚刚', friendNumber, '我到楼下了，你下来的时候把那本书带上，别忘了。']) {
        expect(find.text(said), findsOneWidget);
      }
      expect(find.text('全部关掉'), findsNothing);
      await tester.tap(find.text(friendNumber));
      await tester.tap(find.bySemanticsLabel('关掉'));
      expect(_presses(told), ['open sms-1', 'close sms-1']);
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('more texts: how many, and 全部关掉', (tester) async {
      final told = _nativeHalf(tester, _text(more: 2));
      await _window(tester);
      expect(find.text('还有 2 条新短信'), findsOneWidget);
      await tester.tap(find.text('全部关掉'));
      expect(_presses(told), ['closeAll sms-1']);
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('left alone: the count, flat at its side; a tap expands', (tester) async {
      final told = _nativeHalf(tester, _pill());
      await _window(tester);
      expect(tester.getTopRight(find.byType(RFloatPill)).dx, tester.view.physicalSize.width / 2);
      await tester.tap(find.bySemanticsLabel('3 条新短信，展开'));
      expect(_presses(told), ['expand -']);
      await _show(tester, _pill('left'));
      expect(tester.getTopLeft(find.byType(RFloatPill)).dx, 0);
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('a ringing call: 来电, its phone, the number, 挂断 and 接听', (tester) async {
      final told = _nativeHalf(tester, _ringing);
      await _window(tester);
      for (final said in ['来电', 'G100', friendNumber]) {
        expect(find.text(said), findsOneWidget);
      }
      await tester.tap(find.bySemanticsLabel('挂断'));
      await tester.tap(find.bySemanticsLabel('接听'));
      expect(_presses(told), ['refuse call-1', 'answer call-1']);
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('the call in progress: its time goes on; hang up, back to its page', (tester) async {
      var now = _now;
      final told = _nativeHalf(tester, _call());
      await tester.pumpWidget(FloatWindow(clock: () => now));
      await _frames(tester);
      expect(find.text('04:12'), findsOneWidget);
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('04:13'), findsOneWidget);
      await tester.tap(find.text('04:13'));
      await tester.tap(find.bySemanticsLabel('挂断'));
      expect(_presses(told), ['openCall 1', 'hangUp 1']);
      await _show(tester, _call(state: 'ringing', since: false));
      expect(find.text('正在接通…'), findsOneWidget);
      await _show(tester, _call(state: 'dialing', since: false));
      expect(find.text('正在拨号…'), findsOneWidget);
      // The window goes: nothing of the call is kept, no clock runs on; the next content starts afresh.
      await _show(tester, _call());
      told.clear();
      await _show(tester, null);
      expect(find.byType(RFloatCall), findsNothing);
      await tester.pump(const Duration(seconds: 3));
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(told, isEmpty);
      await _show(tester, _text());
      expect(told.last.$1, 'drawn');
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('the window is as large as what is drawn, and only then on view', (tester) async {
      final told = _nativeHalf(tester, _text(), ratio: 2.625);
      await _window(tester);
      final steps = [for (final c in told) c.$1];
      expect(steps, ['ready', 'size', 'drawn']);
      final size = told[1].$2!;
      expect(size['width'], (_widest * 2.625).ceil());
      expect(told[2].$2, size, reason: 'drawn at the size asked for');
      await _show(tester, _pill());
      expect([for (final c in told.skip(3)) c.$1], ['size', 'drawn']);
      expect(told.last.$2!['kind'], 'pill');
      expect(told.last.$2!['width'] as int, lessThan(110 * 2.625));
      // Hidden and shown again before its engine ended: the same content is said to be drawn again.
      await _show(tester, _pill());
      expect([for (final c in told.skip(5)) c.$1], ['drawn']);
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('large type, long names and a narrow screen: nothing overflows', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      _nativeHalf(tester, {..._text(more: 12), 'maxWidth': 320.0, 'phone': '客厅里那台很旧很旧的手机', 'from': '一个名字特别特别特别长的联系人（公司）'});
      await _window(tester);
      expect(tester.takeException(), isNull);
      await _show(tester, {..._ringing, 'maxWidth': 320.0, 'phone': '客厅里那台很旧很旧的手机'});
      expect(tester.takeException(), isNull);
      await _show(tester, _call());
      expect(tester.takeException(), isNull);
      await _show(tester, {..._text(), 'maxWidth': 900.0});
      expect(tester.getSize(find.byType(RFloatText)).width, RungicTokens.formWidth, reason: 'no wider than a form');
    });
  });

  group('what the app tells it', () {
    // covers: desktop.rungic-link-android-client/E8
    test('only Android has the window', () {
      expect(LinkCapabilities.android.floatingWindow, isTrue);
      expect([LinkCapabilities.ios.floatingWindow, LinkCapabilities.macos.floatingWindow], [false, false]);
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('the phones, by the names and colours of the pages, once per change', (tester) async {
      final two = twoPhones(capabilities: LinkCapabilities.android);
      final sent = recordNativeCalls();
      final window = FloatingWindow(two.services.native, two.services.phones);
      addTearDown(window.dispose);
      Iterable<Object?> phones() => sent.where((c) => c.$2 == 'overlayPhones').map((c) => (c.$3 as Map)['phones']);
      expect(phones(), [[
        {'id': idG100, 'name': 'G100', 'color': 'indigo'},
        {'id': idPixel, 'name': 'Pixel 9', 'color': 'magenta'},
      ]]);
      two.g100.setStatus(LinkStatus.offline);
      expect(phones(), hasLength(1), reason: 'nothing the window shows has changed');
      await two.services.phones.setColor(two.b, 'slate');
      expect(phones(), hasLength(2));
      expect(((phones().last as List)[1] as Map)['color'], 'slate');
    });

    // covers: desktop.rungic-link-android-client/E8
    test('a connected call says since when; one that rings does not', () async {
      final sent = recordNativeCalls();
      Call call(CallState state) => Call(id: '1', number: friendNumber, state: state, since: _now);
      await NativeBridge().reportCalls([call(CallState.ringing), call(CallState.active)], here: {});
      final calls = (sent.singleWhere((c) => c.$2 == 'calls').$3 as Map)['calls'] as List;
      expect([for (final c in calls) (c as Map)['since']], [null, _now.millisecondsSinceEpoch]);
    });

    // covers: desktop.rungic-link-android-client/E8
    test('a text says who it is from apart from the phone in its title', () async {
      final two = twoPhones(capabilities: LinkCapabilities.android);
      final sent = recordNativeCalls();
      two.g100.emit(Event('sms.received', {'message': text(_now, 7, '95338', '【顺丰速运】已到。', 0)}));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final notify = sent.singleWhere((c) => c.$2 == 'notify').$3 as Map;
      expect((notify['title'], notify['sender']), ('顺丰速运 · G100', '顺丰速运'));
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('a conversation on view, and again when Link comes back to it; not one behind another page', (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final two = twoPhones(capabilities: LinkCapabilities.android);
      await loadBoth(two);
      final sent = recordNativeCalls();
      List<Object?> opened() => [for (final c in sent.where((c) => c.$2 == 'conversationOpened')) ((c.$3 as Map)['phone'], (c.$3 as Map)['address'])];
      await tester.pumpWidget(RungicLinkApp(services: two.services));
      await tester.pump();
      expect(opened(), isEmpty);
      await tester.tap(find.text('妈妈'));
      await tester.pumpAndSettle();
      expect(opened(), [(idPixel, mumNumber)]);
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      expect(two.b.sms.viewing, isNull);
      for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      expect(opened(), [(idPixel, mumNumber), (idPixel, mumNumber)]);
      LinkNav.maybeOf(tester.element(find.byKey(const ValueKey('sms-conversation'))))!.open(Section.calls);
      await tester.pumpAndSettle();
      expect(two.b.sms.viewing, isNull);
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('the call in progress tapped: the call page', (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final services = fakeServices(capabilities: LinkCapabilities.android);
      await tester.pumpWidget(RungicLinkApp(services: services));
      await tester.pump();
      Section? section() => LinkNav.maybeOf(tester.element(find.byKey(const ValueKey('sms-list'), skipOffstage: false)))?.section;
      expect(section(), Section.sms);
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage('rungic_link/native',
          const StandardMethodCodec().encodeMethodCall(const MethodCall('notificationAction',
              {'id': 'call-1', 'action': 'openCall', 'info': {'call': '1'}})), (_) {});
      await tester.pumpAndSettle();
      expect(section(), Section.calls);
    });

    // covers: desktop.rungic-link-android-client/E8
    test('a conversation opened while the phone is still away is read once it is back', () async {
      recordNativeCalls();
      final link = FakeLink(identity: testIdentity(), statusNow: LinkStatus.offline)
        ..answer = (op, params) => op == 'sms.list' ? {'messages': [text(_now, 1, friendNumber, '到了', 0)]} : null;
      final sms = SmsCenter(link, NativeBridge())..viewing = friendNumber;
      addTearDown(sms.dispose);
      await sms.open(friendNumber);
      expect(sms.conversations[friendNumber], isNull);
      link.setStatus(LinkStatus.online);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sms.conversations[friendNumber]!.single.text, '到了');
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('设置 › 后台运行: 去设置 until Android allows it, then a switch; nothing where there is no window', (tester) async {
      Map<String, Object?>? overlay = {'granted': false, 'on': false};
      final asked = <String>[];
      final services = fakeServices(capabilities: LinkCapabilities.android);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('rungic_link/native'), (call) async {
        if (call.method.startsWith('overlay')) asked.add('${call.method} ${call.arguments ?? ''}'.trim());
        if (call.method == 'overlaySwitch') overlay!['on'] = (call.arguments as Map)['on'];
        return call.method == 'backgroundInfo' ? {'batteryExempt': true, 'overlay': overlay} : null;
      });
      final care = BackgroundCare(services.native);
      addTearDown(care.dispose);
      final shown = Services(identity: services.identity, native: services.native, discovery: services.discovery,
                             phones: services.phones, capabilities: LinkCapabilities.android, background: care);
      await tester.pumpWidget(RungicLinkApp(services: shown, home: SettingsPage(services: shown)));
      await tester.pumpAndSettle();
      final row = find.text('悬浮窗');
      await tester.ensureVisible(row);
      expect(find.text('去设置'), findsOneWidget);
      expect(asked, isEmpty, reason: 'never asked for by itself');
      await tester.tap(row);
      expect(asked, ['overlayAsk']);

      overlay = {'granted': true, 'on': true};
      await care.refresh();
      await tester.pumpAndSettle();
      expect(find.text('去设置'), findsNothing);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(asked.last, 'overlaySwitch {on: false}');
      expect(care.info!.overlay!.on, isFalse);

      overlay = null;
      await care.refresh();
      await tester.pumpAndSettle();
      expect(row, findsNothing);
    });
  });

  // RL_SHOTS and RL_FONTS as in screens_test.dart: the five states, light and dark, on one ground.
  final out = Platform.environment['RL_SHOTS'], fonts = Platform.environment['RL_FONTS'];
  testWidgets('renders', skip: out == null || fonts == null, (tester) async {
    await tester.runAsync(() async {
      for (final (family, files) in [('Noto Sans', ['NotoSans-Regular.ttf', 'NotoSans-Bold.ttf']),
                                     ('Noto Sans CJK SC', ['NotoSansCJKsc-Regular.otf', 'NotoSansCJKsc-Medium.otf', 'NotoSansCJKsc-Bold.otf'])]) {
        final loader = FontLoader(family);
        for (final file in files) {
          loader.addFont(Future.value(ByteData.sublistView(File('$fonts/$file').readAsBytesSync())));
        }
        await loader.load();
      }
    });
    RungicTokens.fontFamilyOverride = 'Noto Sans';
    RungicTokens.fontFallbackOverride = ['Noto Sans CJK SC'];
    debugDisableShadows = false;
    const key = ValueKey('shot');
    for (final dark in [false, true]) {
      tester.platformDispatcher.platformBrightnessTestValue = dark ? Brightness.dark : Brightness.light;
      for (final (name, content) in [('1', _text()), ('2', _text(more: 2)), ('3', _pill()), ('4', _ringing), ('5', _call())]) {
        _nativeHalf(tester, content);
        await tester.pumpWidget(RepaintBoundary(key: key, child: ColoredBox(
          color: (dark ? rungicDark : rungicLight).background, child: FloatWindow(key: UniqueKey(), clock: () => _now))));
        await _frames(tester);
        await tester.runAsync(() async {
          final image = await tester.renderObject<RenderRepaintBoundary>(find.byKey(key)).toImage(pixelRatio: 2);
          File('$out/float-$name-${dark ? 'dark' : 'light'}.png')
              .writeAsBytesSync((await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
        });
      }
    }
    await tester.pumpWidget(const SizedBox());
    tester.platformDispatcher.clearPlatformBrightnessTestValue();
    debugDisableShadows = true;
  });
}
