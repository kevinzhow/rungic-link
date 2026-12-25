// SPDX-License-Identifier: MIT
//
// 后台运行 against a fake HelperNative: what each state shows on the home, what its tap opens, and
// when nothing is said.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_helper/src/app.dart';
import 'package:rungic_helper/src/native.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'support/fake_native.dart';

Future<FakeNative> pumpHelper(WidgetTester tester, HelperStatus s) async {
  tester.view.physicalSize = const Size(390, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final native = FakeNative(s);
  await tester.pumpWidget(HelperApp(native: native, now: fixedNow));
  await tester.pump();
  return native;
}

Finder notice(String text) => find.descendant(of: find.byType(RNotice), matching: find.textContaining(text));

void main() {
  testWidgets('battery-optimised: the notice and the row ask Android for the exemption', (tester) async {
    final native = await pumpHelper(tester, inBackground(batteryOptimized));
    expect(notice('屏幕关上一阵后，手机可能断开网关连接'), findsOneWidget);
    await tester.tap(notice('允许').last);
    expect(native.calls, ['requestBatteryExemption']);
    await tester.tap(find.text('不受电池优化限制'));
    expect(native.calls, ['requestBatteryExemption', 'requestBatteryExemption']);
  });

  testWidgets('restricted: says the connection drops off screen, and opens the app settings, exempt or not', (tester) async {
    for (final exempt in [true, false]) {
      final native = FakeNative(inBackground(BackgroundStatus(batteryExempt: exempt, restricted: true)));
      tester.view.physicalSize = const Size(390, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(HelperApp(key: UniqueKey(), native: native, now: fixedNow));
      await tester.pump();
      expect(find.byType(RNotice), findsOneWidget);
      expect(notice('离开这一页，网关连接就会断'), findsOneWidget);
      expect(find.text('后台运行被限制了'), findsOneWidget);
      expect(find.text('都开好了'), findsNothing, reason: 'it is not: the connection drops off screen');
      await tester.tap(notice('去设置').last);
      await tester.tap(find.text('允许在后台运行'));
      expect(native.calls, ['openAppSettings', 'openAppSettings']);
      expect(find.text('不受电池优化限制'), findsNothing, reason: 'the restriction comes first');
    }
  });

  testWidgets('back from Settings with all of it allowed: no notice, a quiet row', (tester) async {
    final native = await pumpHelper(tester, inBackground(backgroundRestricted));
    expect(find.byType(RNotice), findsOneWidget);
    native.emit(inBackground(backgroundFine));
    await tester.pump();
    await tester.pump();
    expect(find.byType(RNotice), findsNothing);
    expect(find.text('不受电池优化限制'), findsOneWidget);
    expect(find.text('已允许'), findsOneWidget);
    expect(find.text('都开好了'), findsOneWidget);
    await tester.tap(find.text('不受电池优化限制'));
    expect(native.calls, isEmpty);
  });

  testWidgets('a maker with an autostart switch of its own: where it is', (tester) async {
    final native = await pumpHelper(tester, inBackground(const BackgroundStatus(batteryExempt: true, autostart: 'ColorOS 还要在应用信息里打开“耗电管理”')));
    expect(find.byType(RNotice), findsNothing);
    expect(find.textContaining('ColorOS 还要在应用信息里打开“耗电管理”'), findsOneWidget);
    expect(find.textContaining('助手看不到它开没开'), findsNothing, reason: 'this maker\'s own words instead');
    expect(find.text('应用自启'), findsOneWidget);
    expect(find.text('自启动'), findsNothing, reason: 'one row for one switch');
    await tester.tap(find.text('去系统设置'));
    expect(native.calls, ['openAutostart']);
  });

  testWidgets('nothing to keep up: not a word without a gateway; no notice while the gateway wants 登记 again', (tester) async {
    final native = await pumpHelper(tester, withGateway(const GatewayStatus(), background: const BackgroundStatus(batteryExempt: false, restricted: true)));
    expect(find.text('后台运行'), findsNothing);
    expect(find.byType(RNotice), findsNothing);
    native.emit(withGateway(gatewayMismatch.gateway, pairing: pairingDown, background: backgroundRestricted));
    await tester.pump();
    await tester.pump();
    expect(find.text('后台运行'), findsOneWidget);
    expect(find.textContaining('离开这一页，网关连接就会断'), findsOneWidget, reason: 'the row only');
    expect(find.byType(RNotice), findsOneWidget, reason: '重新登记 only');
  });

  test('the status map (BackgroundCare.kt)', () {
    expect(HelperStatus.fromMap(const {}).background, isNull);
    final b = HelperStatus.fromMap(const {'background': {'batteryExempt': true, 'restricted': true, 'autostart': '自启动'}}).background!;
    expect((b.batteryExempt, b.restricted, b.autostart), (true, true, '自启动'));
  });
}
