// SPDX-License-Identifier: MIT
//
// The gateway on this phone itself (docs/123 §10a): the helper offers 登记 without an address, then
// shows every pairing request; nothing on any page offers to start the 本机服务 (they run as root
// already), complains that they do not run, or talks about another host.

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
  await tester.pumpWidget(HelperApp(key: UniqueKey(), native: native, now: fixedNow));
  await tester.pump();
  return native;
}

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

/// Everything written on the page, also in rows and notices.
String page(WidgetTester tester) => [for (final w in tester.widgetList<Text>(find.byType(Text))) ?w.data].join('\n');

/// Words that belong to the 本机服务, their 授权方式, another host or the loopback address.
const foreign = ['本机服务', '授权', '启动方式', '无线调试', 'Linux', 'rungic-gateway', '命令行', '127.0.0.1', 'container', '经 ', 'Wi-Fi 上', '令牌', '来电和短信', '数据线'];

void expectOwnWordsOnly(WidgetTester tester, String where) {
  final text = page(tester);
  for (final word in foreign) {
    expect(text, isNot(contains(word)), reason: '$where says "$word"');
  }
}

void main() {
  test('the status map: local, looking', () {
    final s = HelperStatus.fromMap(const {'gateway': {'local': true, 'looking': true}, 'pairing': {'local': true}});
    expect((s.gateway.local, s.gateway.looking, s.pairing.local), (true, true, true));
    expect(HelperStatus.fromMap(const {'gateway': <String, Object?>{}}).gateway.local, isFalse);
  });

  testWidgets('first opened: no first-run page about the 授权方式, one row with 登记', (tester) async {
    await pumpHelper(tester, onThisPhone(localFound));
    expect(find.text('登记后就能配对'), findsOneWidget);
    expect(find.text('这台手机上的网关'), findsOneWidget);
    expect(find.text('登记'), findsOneWidget);
    expect(find.text('以后再说'), findsNothing);
    expectOwnWordsOnly(tester, 'the home');
  });

  testWidgets('while it still looks for the gateway: neither page, so the wrong one never flashes', (tester) async {
    final native = await pumpHelper(tester, const HelperStatus(gateway: GatewayStatus(looking: true)));
    expect(page(tester), isEmpty);
    native.emit(const HelperStatus());
    await settle(tester);
    expect(find.text('以后再说'), findsOneWidget, reason: 'no gateway here: the first run as ever');
  });

  testWidgets('登记: which page to open, no address, the digits, 一致 on both', (tester) async {
    final native = await pumpHelper(tester, onThisPhone(localFound));
    await tester.tap(find.text('登记'));
    await settle(tester);
    expect(find.byType(RField), findsNothing);
    expect(page(tester), contains('设置 › 电脑 › 连接电脑'));
    expectOwnWordsOnly(tester, 'the 登记 page');
    await tester.tap(find.text('登记').last);
    expect(native.calls.last, 'gatewayRegister 127.0.0.1');
    native.emit(onThisPhone(localRegistering(const GatewayRegistration(state: 'code', address: '127.0.0.1:47390', via: 'local',
        code: '482913', host: 'container'))));
    await settle(tester);
    expect(find.text('482 913'), findsOneWidget);
    expectOwnWordsOnly(tester, 'the digits');
    await tester.tap(find.text('一致'));
    expect(native.calls.last, 'gatewayConfirmRegister');
    native.emit(onThisPhone(localRegistering(const GatewayRegistration(state: 'waiting', address: '127.0.0.1:47390', via: 'local',
        code: '482913', host: 'container'))));
    await tester.pump();
    await tester.pump();
    expect(find.text('等「连接电脑」页上也点「一致」'), findsOneWidget);
    native.emit(onThisPhone(GatewayStatus(local: true, configured: true, address: '127.0.0.1', phase: GatewayPhase.connected,
        via: 'local', since: at1041, registration: const GatewayRegistration(state: 'done')), pairing: localPairing()));
    await settle(tester);
    expect(page(tester), contains('登记好了'));
    expectOwnWordsOnly(tester, 'registered');
  });

  testWidgets('登记 with the page not open says which one, and can be pressed again', (tester) async {
    final native = await pumpHelper(tester, onThisPhone(localFound));
    await tester.tap(find.text('登记'));
    await settle(tester);
    for (final code in ['not_pairing', 'declined', 'busy', 'refused', 'not_phone_gateway', 'no_answer', 'other']) {
      await tester.tap(find.text('登记').last);
      native.emit(onThisPhone(localRegistering(GatewayRegistration(state: 'failed', address: '127.0.0.1:47390',
          problem: GatewayProblem(code, host: '127.0.0.1', port: 47390)))));
      await settle(tester);
      expectOwnWordsOnly(tester, code);
      if (code == 'not_pairing') expect(page(tester), contains('「连接电脑」页没开着'));
    }
  });

  testWidgets('connected: 随时能配对, the paired computers, nothing to start or stop', (tester) async {
    final native = await pumpHelper(tester, localUp);
    expect(find.text('随时能配对'), findsOneWidget);
    expect(find.text('连着'), findsOneWidget);
    expect(find.text('我的 MacBook'), findsOneWidget);
    for (final button in ['启动', '停止', '开启', '填写']) {
      expect(find.text(button), findsNothing);
    }
    expectOwnWordsOnly(tester, 'the home');
    await tester.tap(find.text('移除'));
    expect(native.calls.last, 'pairForget ab12');
  });

  testWidgets('what keeps it from showing a request comes first in the title', (tester) async {
    for (final (s, title) in [
      (onThisPhone(localConnected, pairing: localPairing(), notifications: false), '还没开通知'),
      (onThisPhone(localConnected, pairing: localPairing(), background: backgroundRestricted), '后台运行被限制了'),
      (onThisPhone(localConnected, pairing: localPairing(gate: PairGate.paused, until: pausedUntil)), '配对暂停了'),
      (onThisPhone(localNot(GatewayPhase.connecting), pairing: localPairing(available: false)), '正在连网关'),
      (onThisPhone(localNot(GatewayPhase.retrying, const GatewayProblem('refused', host: '127.0.0.1', port: 47390)),
          pairing: localPairing(available: false)), '网关没连上'),
      (onThisPhone(localNot(GatewayPhase.mismatch, const GatewayProblem('mismatch')), pairing: localPairing(available: false)), '网关身份对不上'),
      (onThisPhone(localNot(GatewayPhase.notRecognized, const GatewayProblem('not_recognized')), pairing: localPairing(available: false)),
          '网关不认这台手机了'),
    ]) {
      await pumpHelper(tester, s);
      expect(find.text(title), findsOneWidget);
      expectOwnWordsOnly(tester, title);
    }
  });

  testWidgets('out of reach: 重试; the paired computers are not said to be cut off', (tester) async {
    final native = await pumpHelper(tester, onThisPhone(localNot(GatewayPhase.retrying, const GatewayProblem('refused', host: '127.0.0.1', port: 47390)),
        pairing: localPairing(available: false), background: batteryOptimized));
    expect(page(tester), contains('网关没在运行'));
    expect(page(tester), isNot(contains('到不了电脑')));
    await tester.tap(find.text('重试'));
    expect(native.calls.last, 'gatewayRetry');
  });

  testWidgets('不认了 or 身份对不上: 重新登记 goes to the steps, no address to type', (tester) async {
    for (final phase in [GatewayPhase.mismatch, GatewayPhase.notRecognized]) {
      await pumpHelper(tester, onThisPhone(localNot(phase), pairing: localPairing(available: false)));
      await tester.tap(find.text('重新登记'));
      await settle(tester);
      expect(find.byType(RField), findsNothing);
      expect(page(tester), contains('设置 › 电脑 › 连接电脑'));
    }
  });

  testWidgets('配对新设备: this phone\'s own address, never the loopback one', (tester) async {
    await pumpHelper(tester, localUp);
    await tester.tap(find.text('配对新设备'));
    await settle(tester);
    expect(find.text('地址填 192.0.2.77'), findsOneWidget);
    expectOwnWordsOnly(tester, 'with an address');
    await pumpHelper(tester, onThisPhone(localConnected, pairing: localPairing(address: null)));
    await tester.tap(find.text('配对新设备'));
    await settle(tester);
    expect(find.text('地址填这台手机的 IP'), findsOneWidget);
  });

  testWidgets('the confirm page shows every grant: 远程桌面 ticked, Android 画面 not (as 连接电脑)', (tester) async {
    final native = await pumpHelper(tester, onThisPhone(localConnected, pairing: localPairing(request: desktopRequest)));
    await settle(tester);
    expect(find.text('615 027'), findsOneWidget);
    for (final (title, on) in [('短信', true), ('电话和通话声音', true), ('远程桌面', true), ('Android 画面', false)]) {
      expect(tester.widget<RToggleRow>(find.widgetWithText(RToggleRow, title)).value, on, reason: title);
    }
    expect(find.text('Mac'), findsOneWidget);
    expectOwnWordsOnly(tester, 'the confirm page');
    await tester.tap(find.text('一致'));
    expect(native.calls.last, 'pairConfirm 7 accept sms,calls,desktop');
    for (final (end, text) in [('paired', '配对好了：「我的 MacBook」能用这台手机了。'), ('dropped', '没配对「我的 MacBook」：和网关的连接断了。')]) {
      native.emit(onThisPhone(localConnected, pairing: localPairing(outcome: PairOutcome(end, name: '我的 MacBook'))));
      await settle(tester);
      expect(find.text(text), findsOneWidget);
    }
  });

  testWidgets('the 网关 page: no address, route, 本机服务 or other gateway; 停用 says pairing goes on on the page', (tester) async {
    final native = await pumpHelper(tester, localUp);
    await tester.tap(find.text('连着'));
    await settle(tester);
    expect(find.text('换一个网关…'), findsNothing);
    expectOwnWordsOnly(tester, 'the 网关 page');
    await tester.tap(find.text('停用助手配对…'));
    await tester.pump();
    expect(page(tester), contains('「连接电脑」页'));
    expectOwnWordsOnly(tester, 'the question');
    await tester.tap(find.text('停用'));
    await settle(tester);
    expect(native.calls.last, 'gatewayLeave forget');
  });

  testWidgets('后台运行: what is lost is the pairing digits', (tester) async {
    for (final b in [batteryOptimized, backgroundRestricted, backgroundFine]) {
      await pumpHelper(tester, onThisPhone(localConnected, pairing: localPairing(), background: b));
      expect(find.text('后台运行'), findsOneWidget);
      expectOwnWordsOnly(tester, 'background');
    }
  });
}
