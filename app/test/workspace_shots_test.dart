// SPDX-License-Identifier: MIT
// Renders of the joint workspace (docs/123 “几台手机”) from the app itself, in the states of the
// design approved on 2026-12-23 (same names, 01–13, a window and a phone, light and dark):
// G100 and Pixel 9 together in 短信 and 电话, a filter, a conversation, a new text and the choice
// of phone, a call on the other phone, one phone offline, 设置's phones and one phone's page,
// the desktop list and two desktops open as tabs. Offscreen with Noto fonts, as
// test/screens_test.dart; skipped unless RL_SHOTS and RL_FONTS are set.
//
//   RL_SHOTS=out RL_FONTS=fonts flutter test test/workspace_shots_test.dart

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/phones.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'support/two_phones.dart';

final _out = Platform.environment['RL_SHOTS'];
final _fonts = Platform.environment['RL_FONTS'];
const _frame = ValueKey('frame');
const _mum = mumNumber;
const _friend = friendNumber;

Future<void> _family(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final file in files) {
    loader.addFont(Future.value(ByteData.sublistView(File('$_fonts/$file').readAsBytesSync())));
  }
  await loader.load();
}

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    image.dispose();
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await _settle(tester);
}

void main() {
  final skip = _out == null || _fonts == null;

  setUpAll(() async {
    if (skip) return;
    Directory(_out!).createSync(recursive: true);
    await _family('Noto Sans', ['NotoSans-Regular.ttf', 'NotoSans-Bold.ttf']);
    await _family('Noto Sans CJK SC', ['NotoSansCJKsc-Regular.otf', 'NotoSansCJKsc-Medium.otf', 'NotoSansCJKsc-Bold.otf']);
    await _family('Noto Sans Mono', ['NotoSansMono-Regular.ttf', 'NotoSansMono-Bold.ttf']);
    RungicTokens.fontFamilyOverride = 'Noto Sans';
    RungicTokens.fontFallbackOverride = ['Noto Sans CJK SC'];
    RungicTokens.monoFamily = 'Noto Sans Mono';
  });

  for (final brightness in Brightness.values) {
    for (final (form, size, can) in [
      ('window', const Size(1100, 720), LinkCapabilities.macos),
      ('phone', const Size(390, 844), LinkCapabilities.android),
    ]) {
      final phone = form == 'phone';
      final look = '$form-${brightness.name}';

      Future<TwoPhones> show(WidgetTester tester, Section section, {LinkStatus pixelStatus = LinkStatus.online}) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final t = twoPhones(capabilities: can, pixelStatus: pixelStatus, lastSms: const PhoneRoute(idPixel),
                            lastCall: const PhoneRoute(idG100, '1'));
        await tester.runAsync(() => loadBoth(t));
        await tester.pumpWidget(RepaintBoundary(key: _frame, child: RungicLinkApp(services: t.services,
            home: LinkShell(services: t.services, initial: section))));
        await _settle(tester);
        return t;
      }

      Future<void> close(WidgetTester tester) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      }

      group('workspace $look', () {
        testWidgets('短信', (tester) async {
          await show(tester, Section.sms);
          if (!phone) await _tap(tester, find.byKey(const ValueKey('thread-$idPixel-$_mum')));
          await _shot(tester, '01-sms-all-$look');
          await _tap(tester, find.byKey(const ValueKey('filter-$idG100')));
          if (!phone) await _tap(tester, find.byKey(const ValueKey('thread-$idG100-$_friend')));
          await _shot(tester, '02-sms-filter-g100-$look');
          await _tap(tester, find.byKey(const ValueKey('filter-all')));
          await _tap(tester, find.byKey(const ValueKey('thread-$idPixel-$_mum')));
          await _shot(tester, '03-conversation-$look');
          if (phone) await _tap(tester, find.bySemanticsLabel('返回短信列表'));
          await _tap(tester, find.bySemanticsLabel('新短信').first);
          await _shot(tester, '04-new-message-$look');
          await _tap(tester, find.byKey(const ValueKey('route-sms')));
          await _shot(tester, '05-new-message-choose-phone-$look');
          await close(tester);
        }, skip: skip);

        testWidgets('电话', (tester) async {
          final t = await show(tester, Section.calls);
          if (phone) {
            await _shot(tester, '06b-dial-$look');
            await _tap(tester, find.text('最近通话'));
          }
          await _shot(tester, '06-calls-$look');
          if (phone) await _tap(tester, find.text('拨号'));
          await _tap(tester, find.byKey(const ValueKey('route-calls')));
          await _shot(tester, '07-dial-choose-phone-$look');
          await close(tester);

          await show(tester, Section.sms).then((t) async {
            await _tap(tester, find.byKey(const ValueKey('filter-$idG100')));
            if (!phone) await _tap(tester, find.byKey(const ValueKey('thread-$idG100-$_friend')));
            t.pixel.emit(const Event('call.state', {'calls': [{'id': 'c1', 'number': _mum, 'direction': 'in', 'state': 'ringing'}]}));
            await _settle(tester);
            await _shot(tester, '08-ringing-other-phone-$look');
          });
          await close(tester);
          t.services.phones.dispose();
        }, skip: skip);

        testWidgets('手机、设置、远程桌面', (tester) async {
          await show(tester, Section.sms, pixelStatus: LinkStatus.offline);
          await _tap(tester, find.byKey(const ValueKey('thread-$idPixel-$_mum')));
          await _shot(tester, '09-one-phone-offline-$look');
          await close(tester);

          await show(tester, Section.settings);
          await _shot(tester, '10-settings-phones-$look');
          await _tap(tester, find.byKey(const ValueKey('phone-$idPixel')));
          await _shot(tester, '11-settings-one-phone-$look');
          await close(tester);

          await show(tester, Section.desktop);
          await _shot(tester, '12-desktop-list-$look');
          await _tap(tester, find.byKey(const ValueKey('screen-$idG100-desktop')));
          await _tap(tester, find.bySemanticsLabel('再打开一个'));
          await _tap(tester, find.byKey(const ValueKey('screen-$idPixel-android')));
          await _shot(tester, '13-two-desktops-open-$look');
          await close(tester);
        }, skip: skip);
      });
    }
  }
}
