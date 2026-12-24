// SPDX-License-Identifier: MIT
// 远程桌面's list with several phones (docs/123 “几台手机”): every paired phone is a group under its
// mark (RPhoneMark), allowed or not, with its own screens (`desktop.screens`) or one line saying
// why it has none (offline, not allowed, no screen yet); a screen opens that phone's session in a
// tab. One phone alone looks as before (打开哪个屏幕, no mark). The section opens while any phone
// allows `desktop` or `android` (a 网关模式 gateway without rungic-remote offers only `android`, docs/123 §10), and for a phone in
// 网关模式 without either, whose page says how to allow 「Android 画面」.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/call_center.dart';
import 'package:rungic_link_desktop/src/app/phones.dart';
import 'package:rungic_link_desktop/src/app/recent_calls.dart';
import 'package:rungic_link_desktop/src/app/sms_center.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/platform/discovery.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/desktop_page.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'support/fake_services.dart';

const _idA = 'aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11';
const _idB = 'bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22';

const _linux = {'screens': [{'id': 'desktop'}]};
const _both = {'screens': [{'id': 'desktop'}, {'id': 'android', 'state': 'locked'}]};

FakeLink _phone(String id, String name, {Map<String, Object?> screens = _linux, List<String>? grants,
                LinkStatus status = LinkStatus.online, GatewayLink? gateway}) =>
    FakeLink(identity: testIdentity(), idNow: id, nameNow: name, statusNow: status, grantsNow: grants,
             fixtures: {'desktop.screens': screens, 'call.status': const {'calls': [], 'accounts': []}})
      ..gatewayNow = gateway;

/// These phones paired, in this order, as main.dart joins them.
Services _services(List<FakeLink> links, {LinkCapabilities capabilities = LinkCapabilities.macos}) {
  muteNativeChannels();
  final native = QuietNative();
  final phones = Phones.fixed([
    for (final link in links)
      PhoneSession(link: link, sms: SmsCenter(link, native), calls: CallCenter(link, native, recents: RecentCalls(null))),
  ]);
  return Services(identity: testIdentity(), native: native, discovery: LanDiscovery(), phones: phones, capabilities: capabilities);
}

Future<void> _show(WidgetTester tester, Services services, {Size size = const Size(1200, 800), Section? section = Section.desktop}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(RungicLinkApp(services: services, home: LinkShell(services: services, initial: section)));
  await _frames(tester);
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await _frames(tester);
}

/// [phone]'s group: its mark, with several phones.
Finder _group(String phone) => find.byKey(ValueKey('phone-screens-$phone'));
Finder _screen(String phone, String id) => find.byKey(ValueKey('screen-$phone-$id'));
Finder _why(String phone) => find.byKey(ValueKey('no-screens-$phone'));
int _asked(FakeLink link, String op) => link.requests.where((r) => r.$1 == op).length;

/// The name on [phone]'s group mark.
String _markName(WidgetTester tester, String phone) =>
    tester.widget<RPhoneMark>(find.descendant(of: _group(phone), matching: find.byType(RPhoneMark))).name;

/// The texts of the one line [phone] shows instead of screens.
List<String> _line(WidgetTester tester, String phone) {
  final row = tester.widget<RListRow>(_why(phone));
  return [row.title, ?row.subtitle];
}

/// The tab's page on view.
DesktopPage _page(WidgetTester tester) => tester.widget<DesktopPage>(
    find.byWidgetPredicate((w) => w is DesktopPage && w.shown, skipOffstage: false));

void main() {
  // covers: desktop.rungic-link-mac/E10
  testWidgets('one phone: as before, 打开哪个屏幕 and its screens, no mark', (tester) async {
    final g100 = _phone(_idA, 'G100', screens: _both);
    final services = _services([g100]);
    await _show(tester, services);
    expect(find.text('打开哪个屏幕'), findsOneWidget);
    expect(find.byType(RPhoneMark), findsNothing);
    expect(tester.widget<RListRow>(_screen(_idA, 'desktop')).subtitle, 'Rungic 的 Linux 桌面，用这台电脑的鼠标和键盘操作');
    expect(tester.widget<RListRow>(_screen(_idA, 'android')).subtitle, '已锁定，打开后可以在键盘上输入密码');
    expect(_why(_idA), findsNothing);
    expect(_asked(g100, 'desktop.screens'), 1);

    await _tap(tester, _screen(_idA, 'android'));
    expect(_page(tester).phone, same(services.phones.sessions.single));
    expect(_page(tester).screen, 'android');
    await _close(tester);
  });

  // covers: desktop.rungic-link-mac/E10
  testWidgets('two phones: both groups under their marks; a screen opens its own phone’s session', (tester) async {
    final g100 = _phone(_idA, 'G100');
    final pixel = _phone(_idB, 'Pixel 9', screens: _both);
    final services = _services([g100, pixel]);
    final [a, b] = services.phones.sessions;
    await _show(tester, services);
    expect(_markName(tester, _idA), 'G100');
    expect(_markName(tester, _idB), 'Pixel 9');
    expect(tester.getTopLeft(_group(_idA)).dy, lessThan(tester.getTopLeft(_group(_idB)).dy), reason: 'pairing order');
    expect(find.text('打开哪个屏幕'), findsNothing);
    expect(_screen(_idA, 'desktop'), findsOneWidget);
    expect(_screen(_idA, 'android'), findsNothing);
    expect(_screen(_idB, 'desktop'), findsOneWidget);
    expect(_screen(_idB, 'android'), findsOneWidget);

    await _tap(tester, _screen(_idB, 'android'));
    expect(_page(tester).phone, same(b));
    expect(_page(tester).screen, 'android');
    expect(_asked(g100, 'desktop.session'), 0);

    await _tap(tester, find.bySemanticsLabel('回到列表（不断开）'));
    await _tap(tester, _screen(_idA, 'desktop'));
    expect(_page(tester).phone, same(a));
    expect(_page(tester).screen, 'desktop');
    expect(_asked(pixel, 'desktop.screens'), 1);
    expect(_asked(g100, 'desktop.screens'), 1);
    await _close(tester);
  });

  // covers: desktop.rungic-link-mac/E10
  testWidgets('a phone without screens still has its group, with one line saying why', (tester) async {
    // 2026-12-23, a phone in 网关模式 paired with 短信 and 电话: its gateway offers no `desktop`, and
    // `android` only when Rungic 助手 confirms a pairing with 「Android 画面」 on.
    const gatewayMode = GatewayLink(up: true, via: 'wifi');
    final cases = <(String, FakeLink, LinkCapabilities, List<String>)>[
      ('offline', _phone(_idB, 'X70', status: LinkStatus.offline), LinkCapabilities.macos, ['手机不在线，稍后会自动重连']),
      ('connecting', _phone(_idB, 'X70', status: LinkStatus.connecting), LinkCapabilities.macos, ['正在连接…']),
      ('not allowed (hello’s grants)', _phone(_idB, 'X70', grants: ['sms', 'calls']), LinkCapabilities.macos, [
        '手机没有允许这台电脑使用远程桌面',
        '在手机上打开 Rungic 的 设置 › 连接电脑，点这台电脑，在「允许这台电脑」里打开「远程桌面」',
      ]),
      ('not allowed, on a phone', _phone(_idB, 'X70', grants: ['sms', 'calls']), LinkCapabilities.android, [
        '手机没有允许这台设备使用远程桌面',
        '在手机上打开 Rungic 的 设置 › 连接电脑，点这台设备，在「允许这台电脑」里打开「远程桌面」',
      ]),
      ('not_granted from desktop.screens', _phone(_idB, 'X70')
        ..answer = ((op, _) => op == 'desktop.screens' ? throw const LinkError('not_granted', 'desktop is not allowed for this computer') : null),
       LinkCapabilities.macos, [
        '手机没有允许这台电脑使用远程桌面',
        '在手机上打开 Rungic 的 设置 › 连接电脑，点这台电脑，在「允许这台电脑」里打开「远程桌面」',
      ]),
      ('网关模式 without android', _phone(_idB, 'X70', grants: ['sms', 'calls'], gateway: gatewayMode), LinkCapabilities.android, [
        '手机没有允许这台设备看 Android 画面',
        '在手机上打开 Rungic 助手，在「配对连接」里移除这台设备，再配对一次；配对时在「允许它用」里打开「Android 画面」',
      ]),
      ('网关模式 without android, on a Mac', _phone(_idB, 'X70', grants: ['sms', 'calls'], gateway: gatewayMode), LinkCapabilities.macos, [
        '手机没有允许这台电脑看 Android 画面',
        '在手机上打开 Rungic 助手，在「配对连接」里移除这台电脑，再配对一次；配对时在「允许它用」里打开「Android 画面」',
      ]),
      ('网关模式 with android, a gateway from before it gave the screen', _phone(_idB, 'X70', grants: ['sms', 'calls', 'android'], gateway: gatewayMode)
        ..answer = ((op, _) => op == 'desktop.screens' ? throw const LinkError('not_granted', 'desktop is not allowed for this computer') : null),
       LinkCapabilities.android, [
        '这台手机还不能远程画面',
        '网关模式下，192.0.2.86 上的网关还没有手机的画面',
      ]),
      ('no screen listed', _phone(_idB, 'X70', screens: const {'screens': []}), LinkCapabilities.macos, [
        '这台手机还不能远程画面',
        '手机没有列出能打开的屏幕',
      ]),
    ];
    for (final (name, x70, capabilities, line) in cases) {
      final g100 = _phone(_idA, 'G100');
      final services = _services([g100, x70], capabilities: capabilities);
      await _show(tester, services, size: capabilities.touchFirst ? const Size(393, 852) : const Size(1200, 800));
      expect(_markName(tester, _idA), 'G100', reason: name);
      expect(_screen(_idA, 'desktop'), findsOneWidget, reason: name);
      expect(_markName(tester, _idB), 'X70', reason: name);
      expect(_screen(_idB, 'desktop'), findsNothing, reason: name);
      expect(_line(tester, _idB), line, reason: name);
      final asked = x70.status == LinkStatus.online && x70.grants.any(['desktop', 'android'].contains);
      expect(_asked(x70, 'desktop.screens'), asked ? 1 : 0, reason: '$name: asked only when online and allowed');
      expect(tester.widget<RListRow>(_why(_idB)).onTap, isNull, reason: '$name: not a way in');
      await _close(tester);
    }
  });

  // covers: desktop.rungic-link-mac/E10
  testWidgets('网关模式, allowed Android 画面 alone: its Android screen is listed and opens', (tester) async {
    // 2026-12-23: a phone in 网关模式, paired with 「Android 画面」 and without 远程桌面 (its gateway offers none).
    final x70 = _phone(_idB, 'X70', grants: ['sms', 'calls', 'android'], gateway: const GatewayLink(up: true, via: 'usb'),
                       screens: const {'screens': [{'id': 'android', 'state': 'awake'}]});
    final services = _services([_phone(_idA, 'G100'), x70]);
    await _show(tester, services);
    expect(_why(_idB), findsNothing);
    expect(_screen(_idB, 'desktop'), findsNothing);
    expect(tester.widget<RListRow>(_screen(_idB, 'android')).subtitle, '手机上的 Android 画面，带返回、主屏幕等按键');
    expect(_asked(x70, 'desktop.screens'), 1);
    await _tap(tester, _screen(_idB, 'android'));
    expect(_page(tester).phone, same(services.phones.sessions.last));
    expect(_page(tester).screen, 'android');
    await _close(tester);
  });

  // covers: desktop.rungic-link-mac/E10
  testWidgets('an answer without a list (an older gateway) or another error: the one screen its grants name', (tester) async {
    for (final (x70, screen) in [
      (_phone(_idB, 'X70', screens: const {}), 'desktop'),
      (_phone(_idB, 'X70')..answer = ((op, _) => op == 'desktop.screens' ? throw const LinkError('unknown_op', '') : null), 'desktop'),
      (_phone(_idB, 'X70', screens: const {}, grants: ['sms', 'android']), 'android'),
    ]) {
      await _show(tester, _services([_phone(_idA, 'G100'), x70]));
      expect(_why(_idB), findsNothing);
      expect(_screen(_idB, screen), findsOneWidget, reason: '${x70.grants}');
      expect(_screen(_idB, screen == 'desktop' ? 'android' : 'desktop'), findsNothing, reason: '${x70.grants}');
      await _close(tester);
    }
  });

  // covers: desktop.rungic-link-mac/E10
  testWidgets('offline: 重试 connects now; back online, the phone’s screens are listed again', (tester) async {
    final g100 = _phone(_idA, 'G100');
    final x70 = _phone(_idB, 'X70', screens: _both, status: LinkStatus.offline);
    await _show(tester, _services([g100, x70]));
    expect(_line(tester, _idB), ['手机不在线，稍后会自动重连']);
    final before = x70.connectsAsked;
    await _tap(tester, find.descendant(of: _why(_idB), matching: find.text('重试')));
    expect(x70.connectsAsked, before + 1);
    x70.setStatus(LinkStatus.online);
    await _frames(tester);
    expect(_why(_idB), findsNothing);
    expect(_screen(_idB, 'android'), findsOneWidget);
    expect(_asked(x70, 'desktop.screens'), 1);
    x70.setStatus(LinkStatus.offline);
    await _frames(tester);
    expect(_line(tester, _idB), ['手机不在线，稍后会自动重连']);
    x70.setStatus(LinkStatus.online);
    await _frames(tester);
    expect(_asked(x70, 'desktop.screens'), 2, reason: 'listed again on each return');
    await _close(tester);
  });

  // covers: desktop.rungic-link-mac/E10
  testWidgets('a phone gone offline with a screen open: the line says why, and its open screen is still a way back', (tester) async {
    final g100 = _phone(_idA, 'G100');
    final pixel = _phone(_idB, 'Pixel 9');
    final services = _services([g100, pixel]);
    await _show(tester, services);
    await _tap(tester, _screen(_idB, 'desktop'));
    await _tap(tester, find.bySemanticsLabel('回到列表（不断开）'));
    pixel.setStatus(LinkStatus.offline);
    await _frames(tester);
    expect(_line(tester, _idB), ['手机不在线，稍后会自动重连']);
    expect(tester.widget<RListRow>(_screen(_idB, 'desktop')).value, '已打开');
    await _tap(tester, _screen(_idB, 'desktop'));
    expect(_page(tester).phone, same(services.phones.sessions.last));
    await _close(tester);
  });

  // covers: desktop.rungic-link-mac/E10
  testWidgets('远程桌面 opens while any phone allows it', (tester) async {
    bool tab(WidgetTester tester) => tester.widget<RSectionTab>(find.byKey(const ValueKey('tab-desktop'))).enabled;
    bool side(WidgetTester tester) =>
        tester.widget<RNavItem>(find.ancestor(of: find.text('远程桌面'), matching: find.byType(RNavItem))).enabled;
    RListRow panel(WidgetTester tester) => tester.widget<RListRow>(find.widgetWithText(RListRow, '远程桌面'));
    for (final (name, otherGrants, otherAllows) in [
      ('the second phone allows it', null, true),
      ('the second phone allows Android 画面 alone (网关模式)', ['sms', 'calls', 'android'], true),
      ('no phone allows it', ['sms', 'calls'], false),
    ]) {
      List<FakeLink> phones() => [
        _phone(_idA, 'X70', grants: ['sms', 'calls']),
        _phone(_idB, 'G100', grants: otherGrants),
      ];
      await _show(tester, _services(phones(), capabilities: LinkCapabilities.android), size: const Size(393, 852), section: Section.sms);
      expect(tab(tester), otherAllows, reason: '$name: the bar at the bottom');
      await _close(tester);
      await _show(tester, _services(phones()), section: Section.sms);
      expect(side(tester), otherAllows, reason: '$name: the sidebar');
      await _close(tester);
      await _show(tester, _services(phones()), size: const Size(380, 560), section: null);
      expect(panel(tester).enabled, otherAllows, reason: '$name: the menu-bar panel');
      await _close(tester);
    }
  });

  // covers: desktop.rungic-link-mac/E10
  testWidgets('网关模式 without Android 画面: 远程桌面 opens on how to allow it; elsewhere it stays shut', (tester) async {
    // 2026-12-23, a phone in 网关模式 paired with 短信 and 电话 only, the one phone: 远程桌面 was greyed out,
    // so the line saying how to allow 「Android 画面」 could not be reached.
    bool tab(WidgetTester tester) => tester.widget<RSectionTab>(find.byKey(const ValueKey('tab-desktop'))).enabled;
    bool side(WidgetTester tester) =>
        tester.widget<RNavItem>(find.ancestor(of: find.text('远程桌面'), matching: find.byType(RNavItem))).enabled;
    RListRow panel(WidgetTester tester) => tester.widget<RListRow>(find.widgetWithText(RListRow, '远程桌面'));
    for (final (name, gateway, opens) in [
      ('网关模式', const GatewayLink(up: true, via: 'usb'), true),
      ('not 网关模式 (the phone’s own gateway)', null, false),
    ]) {
      FakeLink x70() => _phone(_idB, 'X70', grants: ['sms', 'calls'], gateway: gateway);
      final link = x70();
      await _show(tester, _services([link], capabilities: LinkCapabilities.android), size: const Size(393, 852), section: Section.sms);
      expect(tab(tester), opens, reason: '$name: the bar at the bottom');
      if (opens) {
        await _tap(tester, find.byKey(const ValueKey('tab-desktop')));
        expect(_line(tester, _idB), [
          '手机没有允许这台设备看 Android 画面',
          '在手机上打开 Rungic 助手，在「配对连接」里移除这台设备，再配对一次；配对时在「允许它用」里打开「Android 画面」',
        ]);
        expect(_asked(link, 'desktop.screens'), 0, reason: 'nothing to ask without the grant');
      }
      await _close(tester);
      await _show(tester, _services([x70()]), section: Section.sms);
      expect(side(tester), opens, reason: '$name: the sidebar');
      await _close(tester);
      await _show(tester, _services([x70()]), size: const Size(380, 560), section: null);
      expect(panel(tester).enabled, opens, reason: '$name: the menu-bar panel');
      expect(panel(tester).subtitle, '手机没有允许这台电脑使用', reason: name);
      await _close(tester);
    }
  });

  test('the reason known before asking: offline first, then the grants: desktop or android', () {
    final link = _phone(_idB, 'X70', grants: ['sms', 'calls'], status: LinkStatus.offline);
    expect(noScreensBefore(link), NoScreens.offline);
    link.statusNow = LinkStatus.online;
    expect(noScreensBefore(link), NoScreens.notAllowed);
    link.gatewayNow = const GatewayLink(up: true);
    expect(noScreensBefore(link), NoScreens.notAllowed, reason: '网关模式: allowed on the phone when pairing');
    link.grantsNow = ['sms', 'calls', 'android'];
    expect(noScreensBefore(link), isNull);
    link
      ..gatewayNow = null
      ..grantsNow = ['android'];
    expect(noScreensBefore(link), isNull);
    link.grantsNow = ['sms', 'calls', 'desktop'];
    expect(noScreensBefore(link), isNull);
  });
}
