// SPDX-License-Identifier: MIT
// The joint workspace (docs/123 “几台手机”, the design of 2026-12-23): one list of every phone's
// texts and calls, each marked with its phone (colour and name), a filter for each; the same
// number on two phones is two conversations; a reply goes out on the conversation's phone; a new
// text or call goes out first on the phone that has talked to that number, else the one last used,
// never an offline one; a call back uses the call's phone; an offline phone says so where it shows;
// several remote desktops stay open as tabs; the status (Android's ongoing notification) names
// every phone.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/phones.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/desktop_page.dart';
import 'package:rungic_link_desktop/src/ui/phone_look.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'support/two_phones.dart';

const _window = Size(1200, 800);
const _mum = mumNumber;
const _friend = friendNumber;

Future<TwoPhones> _show(WidgetTester tester, Section section,
    {LinkStatus pixelStatus = LinkStatus.online, PhoneRoute? lastSms, PhoneRoute? lastCall,
     LinkCapabilities capabilities = LinkCapabilities.macos, Size size = _window}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final t = twoPhones(pixelStatus: pixelStatus, lastSms: lastSms, lastCall: lastCall, capabilities: capabilities);
  await tester.runAsync(() => loadBoth(t));
  await tester.pumpWidget(RungicLinkApp(services: t.services, home: LinkShell(services: t.services, initial: section)));
  await _settle(tester);
  return t;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

Finder _thread(String phone, String address) => find.byKey(ValueKey('thread-$phone-$address'));

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await _settle(tester);
}

void main() {
  group('短信', () {
    // covers: desktop.rungic-link-mac/E10
    testWidgets('one list of both phones, newest first, each row marked; the filter shows one phone', (tester) async {
      await _show(tester, Section.sms);
      final rows = [
        for (final e in find.byWidgetPredicate((w) => w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('thread-')).evaluate())
          (e.widget.key! as ValueKey<String>).value,
      ];
      expect(rows, [
        'thread-$idG100-95338',
        'thread-$idPixel-$_mum',
        'thread-$idG100-95555',
        'thread-$idPixel-$colleagueNumber',
        'thread-$idG100-$_friend',
        'thread-$idPixel-10010',
        'thread-$idG100-10086',
      ]);
      expect(find.descendant(of: _thread(idPixel, _mum), matching: find.text('Pixel 9')), findsOneWidget);
      expect(find.descendant(of: _thread(idG100, '95338'), matching: find.text('G100')), findsOneWidget);

      await _tap(tester, find.byKey(const ValueKey('filter-$idPixel')));
      expect(_thread(idG100, '95338'), findsNothing);
      expect(_thread(idPixel, _mum), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('filter-all')));
      expect(_thread(idG100, '95338'), findsOneWidget);
      await _close(tester);
    });

    // covers: desktop.rungic-link-mac/E10
    testWidgets('the same number on both phones is two conversations; a reply goes out on its own phone', (tester) async {
      final t = await _show(tester, Section.sms);
      // G100 also has 妈妈's number: two rows, one per phone.
      final g100 = t.g100.answer!;
      t.g100.answer = (op, params) => op == 'sms.threads'
          ? {'threads': [...(g100(op, params)!['threads']! as List), thread(text(DateTime.now(), 40, _mum, '到家了吗', 1, sub: 1))]}
          : g100(op, params);
      await tester.runAsync(t.a.sms.refresh);
      await _settle(tester);
      expect(_thread(idG100, _mum), findsOneWidget);
      expect(_thread(idPixel, _mum), findsOneWidget);

      await _tap(tester, _thread(idPixel, _mum));
      expect(find.text('从 Pixel 9 回复'), findsOneWidget);
      await tester.enterText(find.descendant(of: find.byType(RField), matching: find.byType(EditableText)).last, '好的');
      await tester.pump();
      await _tap(tester, find.byWidgetPredicate((w) => w is RCircleButton && w.label == '发送'));
      expect([for (final r in t.pixel.requests) if (r.$1 == 'sms.send') r.$2['to']], [_mum]);
      expect(t.g100.requests.where((r) => r.$1 == 'sms.send'), isEmpty);
      expect(t.services.phones.lastUsed(PhoneUse.sms)?.phone, idPixel);
      await _close(tester);
    });

    // covers: desktop.rungic-link-mac/E10
    testWidgets('a new text: the phone that has talked to the number, else the one last used, never an offline one', (tester) async {
      PhoneSim? first(TwoPhones t, String number) => defaultPhoneSim(t.services.phones, PhoneUse.sms, number: number,
          history: (n) => n == _friend ? t.a : n == _mum ? t.b : null);

      var t = twoPhones(lastSms: const PhoneRoute(idPixel));
      await tester.runAsync(() => loadBoth(t));
      expect(first(t, _friend)?.route, const PhoneRoute(idG100, '1'), reason: 'G100 has the conversation, on its default SIM');
      expect(first(t, '95599')?.route.phone, idPixel, reason: 'nobody has: the one last used');

      t = twoPhones(lastSms: const PhoneRoute(idPixel), pixelStatus: LinkStatus.offline);
      await tester.runAsync(() => loadBoth(t));
      expect(first(t, _mum)?.route.phone, idG100, reason: 'Pixel 9 is offline: not the default');
      expect(first(t, '95599')?.route.phone, idG100);

      // On screen: the composer says where it goes out and offers both, offline greyed out.
      t = await _show(tester, Section.sms, lastSms: const PhoneRoute(idG100, '3'), pixelStatus: LinkStatus.offline);
      await _tap(tester, find.bySemanticsLabel('新短信').first);
      expect(find.text('从 G100 · 中国移动 发'), findsOneWidget);
      expect(find.text('上次用的，点一下换'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('route-sms')));
      expect(find.text('从哪台手机发'), findsOneWidget);
      final pixel = tester.widget<RChoiceRow>(find.byWidgetPredicate((w) => w is RChoiceRow && w.title.startsWith('Pixel 9')));
      expect(pixel.enabled, isFalse);
      expect(pixel.dot, isNotNull);
      expect(find.descendant(of: find.byType(RChoiceRow), matching: find.byType(RPhoneDot)), findsNWidgets(3));
      await _close(tester);
    });

    // covers: desktop.rungic-link-mac/E10
    testWidgets('a phone remembered without its SIM (the 57cb8211 file) is 上次用的 on the SIM it starts on, only', (tester) async {
      final t = twoPhones(lastSms: const PhoneRoute(idG100));
      await tester.runAsync(() => loadBoth(t));
      final phones = t.services.phones;
      final first = defaultPhoneSim(phones, PhoneUse.sms)!;
      expect(first.route, const PhoneRoute(idG100, '1'), reason: 'G100 on its default SIM');
      expect(usedLast(phones, PhoneUse.sms, first), isTrue);
      final other = phoneSims(phones, PhoneUse.sms).firstWhere((p) => p.route == const PhoneRoute(idG100, '3'));
      expect(usedLast(phones, PhoneUse.sms, other, shown: first), isFalse);
      expect(usedLast(phones, PhoneUse.sms, first, shown: first), isTrue);
    });

    // covers: desktop.rungic-link-mac/E10
    testWidgets('an offline phone: its conversation says so and cannot be answered; the other phone carries on', (tester) async {
      final t = await _show(tester, Section.sms, pixelStatus: LinkStatus.offline);
      expect(_thread(idPixel, _mum), findsOneWidget, reason: 'what it read before stays');
      await _tap(tester, _thread(idPixel, _mum));
      expect(find.text('Pixel 9 离线：这里是上次读到的短信。连上后才能回复。'), findsOneWidget);
      expect(find.text('Pixel 9 离线'), findsWidgets);
      await _tap(tester, find.text('重试').first);
      expect(t.pixel.connectsAsked, greaterThan(0));
      await _tap(tester, _thread(idG100, '95338'));
      expect(find.textContaining('离线：这里是上次读到的短信'), findsNothing);
      await _close(tester);
    });
  });

  group('电话', () {
    // covers: desktop.rungic-link-mac/E10
    testWidgets('recent calls of both phones in one list; 回拨 uses the call’s phone; dialling the last used', (tester) async {
      final t = await _show(tester, Section.calls, lastCall: const PhoneRoute(idG100, '3'));
      expect(find.text(_mum), findsOneWidget);
      expect(find.text(landline), findsOneWidget);
      await _tap(tester, find.byWidgetPredicate((w) => w is RIconButton && w.label == '用 Pixel 9 回拨 $_mum'));
      expect([for (final r in t.pixel.requests) if (r.$1 == 'call.dial') r.$2['number']], [_mum]);
      expect(t.g100.requests.where((r) => r.$1 == 'call.dial'), isEmpty);

      await _tap(tester, find.byKey(const ValueKey('filter-$idG100')));
      expect(find.text(_mum), findsNothing);
      expect(t.services.phones.filter(PhoneUse.sms), isNull, reason: 'the text list keeps its own filter');
      await _close(tester);
    });

    // covers: desktop.rungic-link-mac/E10
    testWidgets('a new number goes out on the phone last used for calls, with its SIM', (tester) async {
      final t = await _show(tester, Section.calls, lastCall: const PhoneRoute(idG100, '3'));
      await tester.enterText(find.descendant(of: find.byType(RField), matching: find.byType(EditableText)).first, '95599');
      await _settle(tester);
      expect(find.text('用 G100 · 中国移动 打'), findsOneWidget);
      await _tap(tester, find.byWidgetPredicate((w) => w is RPrimaryButton && w.label == '拨打'));
      expect([for (final r in t.g100.requests) if (r.$1 == 'call.dial') (r.$2['number'], r.$2['account'])], [('95599', '3')]);
      await _close(tester);
    });
  });

  group('远程桌面', () {
    // covers: desktop.rungic-link-mac/E10
    testWidgets('screens of both phones open at once as tabs; 回到列表 keeps them; × closes only its own', (tester) async {
      await _show(tester, Section.desktop);
      await _tap(tester, find.byKey(const ValueKey('screen-$idG100-desktop')));
      expect(find.byKey(const ValueKey('tab-$idG100-desktop')), findsOneWidget);
      await _tap(tester, find.bySemanticsLabel('再打开一个'));
      await _tap(tester, find.byKey(const ValueKey('screen-$idPixel-desktop')));
      expect(find.byKey(const ValueKey('tab-$idG100-desktop')), findsOneWidget);
      expect(find.byKey(const ValueKey('tab-$idPixel-desktop')), findsOneWidget);
      expect(find.byType(DesktopPage, skipOffstage: false), findsNWidgets(2), reason: 'both stay connected');
      RDesktopTab tab(String id) => tester.widget<RDesktopTab>(find.byKey(ValueKey('tab-$id-desktop')));
      expect(tab(idPixel).current, isTrue);

      await _tap(tester, find.byKey(const ValueKey('tab-$idG100-desktop')));
      expect(tab(idG100).current, isTrue);
      expect(find.byType(DesktopPage, skipOffstage: false), findsNWidgets(2));

      await _tap(tester, find.bySemanticsLabel('回到列表（不断开）'));
      expect(find.text('已打开'), findsNWidgets(2));
      expect(find.byType(DesktopPage, skipOffstage: false), findsNWidgets(2));

      await _tap(tester, find.byKey(const ValueKey('screen-$idPixel-desktop')));
      await _tap(tester, find.bySemanticsLabel('关掉 ${tab(idPixel).label}'));
      expect(find.byKey(const ValueKey('tab-$idPixel-desktop')), findsNothing);
      expect(find.byKey(const ValueKey('tab-$idG100-desktop')), findsOneWidget);
      expect(find.byType(DesktopPage, skipOffstage: false), findsOneWidget);
      await _close(tester);
    });
  });

  group('the status', () {
    // covers: desktop.rungic-link-android-client/E1
    test('names every phone (Android’s ongoing notification, the menu bar’s tooltip)', () async {
      final t = twoPhones(pixelStatus: LinkStatus.offline);
      final status = presenceStatus(t.services.phones);
      expect(status.title, '1/2 台在线');
      expect(status.tooltip, startsWith('G100 · '));
      expect(status.tooltip, contains('；Pixel 9 · 离线'));
      t.services.phones.dispose();
    });
  });

  group('设置', () {
    // covers: desktop.rungic-link-mac/E10
    testWidgets('both phones listed with their colour and name; the same on a phone’s width', (tester) async {
      for (final (can, size) in [(LinkCapabilities.macos, _window), (LinkCapabilities.android, const Size(390, 844))]) {
        await _show(tester, Section.settings, capabilities: can, size: size);
        for (final id in [idG100, idPixel]) {
          final row = find.byKey(ValueKey('phone-$id'));
          expect(row, findsOneWidget, reason: can.platform);
          expect(find.descendant(of: row, matching: find.byType(RPhoneDot)), findsOneWidget);
        }
        expect(find.text('添加手机'), findsOneWidget);
        await _close(tester);
      }
    });
  });
}
