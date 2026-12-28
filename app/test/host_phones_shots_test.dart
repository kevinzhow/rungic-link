// SPDX-License-Identifier: MIT
// Renders of the list of a gateway host's phones (docs/123 §4 `phones`), reached as a person does: 设置 ›
// 添加手机, an address without a port, 连接. A window and a phone, light and dark, and with 200 % text.
// Offscreen with Noto fonts, as test/workspace_shots_test.dart; skipped unless RL_SHOTS and RL_FONTS are
// set. RL_HOST: the address typed (default localhost); it must resolve to this machine, whose port
// 47390 must be free.
//
//   RL_SHOTS=out RL_FONTS=fonts flutter test test/host_phones_shots_test.dart

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/protocol/identity.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/pair_page.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'support/fake_gateway.dart';
import 'support/two_phones.dart';

final _out = Platform.environment['RL_SHOTS'];
final _fonts = Platform.environment['RL_FONTS'];
final _host = Platform.environment['RL_HOST'] ?? 'localhost';
const _frame = ValueKey('frame');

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
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Map<String, Object?> _phone(String name, String id, int port, {bool connected = true}) =>
    {'name': name, 'phoneId': id, 'port': port, 'connected': connected, 'pairing': connected};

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

  // G100 is paired here already (support/two_phones.dart).
  final usual = [
    _phone('moto X70 Air Pro', 'a1' * 32, 47390),
    _phone('G100', idG100, 47392),
    _phone('G100S', 'c3' * 32, 47394, connected: false),
    _phone('书房抽屉里那台 motorola razr 60 Ultra 折叠屏备用机', 'd4' * 32, 47396),
  ];
  final namesakes = [
    _phone('moto X70 Air Pro', 'a1' * 32, 47390),
    _phone('moto X70 Air Pro', 'b2' * 32, 47392),
    _phone('书房抽屉里那台 motorola razr 60 Ultra 折叠屏备用机', 'd4' * 32, 47394, connected: false),
  ];

  for (final brightness in Brightness.values) {
    for (final (form, size, can) in [
      ('window', const Size(1100, 720), LinkCapabilities.macos),
      ('phone', const Size(390, 844), LinkCapabilities.android),
    ]) {
      for (final (what, phones, scale) in [('list', usual, 1.0), ('list-text200', usual, 2.0), ('same-name', namesakes, 1.0)]) {
        final name = '$what-$form-${brightness.name}';
        testWidgets(name, (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.platformBrightnessTestValue = brightness;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearAllTestValues);
          final identity = LinkIdentity.generate();
          final gateway = (await tester.runAsync(() => FakeGateway.start(identity, port: defaultPort, onConnection: (peer) async {
            final info = (await peer.next())!;
            peer.send({'id': info['id'], 'ok': true, 'v': 1, 'name': 'moto X70 Air Pro', 'phoneId': identity.id, 'pairing': true, 'phones': phones});
          })))!;
          addTearDown(gateway.close);
          final t = twoPhones(capabilities: can);
          await tester.runAsync(() => loadBoth(t));
          // The tab bar of a narrow window does not fit 200 % text (RSectionTab): the page alone there.
          final alone = form == 'phone' && scale > 1;
          await tester.pumpWidget(RepaintBoundary(key: _frame, child: RungicLinkApp(services: t.services,
              home: alone
                  ? REdgeFrame(body: PairPage(services: t.services, adding: true))
                  : LinkShell(services: t.services, initial: Section.settings))));
          await _settle(tester);
          if (!alone) {
            await tester.ensureVisible(find.text('添加手机'));
            await tester.tap(find.text('添加手机'));
            await _settle(tester);
          }
          await tester.enterText(find.byType(EditableText), _host);
          await tester.pump();
          await tester.ensureVisible(find.text('连接'));
          await tester.tap(find.text('连接'));
          await _settle(tester);
          expect(find.text('$_host 上的手机'), findsOneWidget);
          await _shot(tester, name);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 1));
        }, skip: skip);
      }
    }
  }
}
