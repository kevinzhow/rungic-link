// SPDX-License-Identifier: MIT
// Several phones on one gateway host (docs/123 §4 `phones`): an address typed without a port asks the
// host first. No list: that address is the phone, as always. One phone: paired with it. Several: they
// are listed, and the one picked is dialled at its own port and held to its certificate. An address
// with a port and a phone found on the LAN are never asked for a list. The page is the real one, over
// real TLS connections to phones on 127.0.0.1.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/call_center.dart';
import 'package:rungic_link_desktop/src/app/phones.dart';
import 'package:rungic_link_desktop/src/app/recent_calls.dart';
import 'package:rungic_link_desktop/src/app/sms_center.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/platform/discovery.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/identity.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/pairing.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/store.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/pair_page.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'support/fake_gateway.dart';
import 'support/fake_services.dart';

/// A phone's gateway taking pairings: every request it got, the digits it shows, the `phones` it lists.
class _Phone {
  _Phone(this.name, this.identity);

  final String name;
  final LinkIdentity identity;
  late final FakeGateway gateway;
  List<Map<String, Object?>>? phones;

  /// What 一致 on the phone answers: the grants, or a refusal.
  bool agrees = true;
  final asked = <String>[];

  /// Set: the digits are up on the phone, its answer to the computer waits for this.
  Completer<void>? holding;
  String? code;

  String get id => identity.id;
  late final int port = gateway.port;

  static Future<_Phone> start(String name, LinkIdentity identity) async {
    final phone = _Phone(name, identity);
    phone.gateway = await FakeGateway.start(identity, onConnection: phone._serve);
    return phone;
  }

  Map<String, Object?> entry({bool connected = true, String? name, int? port}) =>
      {'name': name ?? this.name, 'phoneId': id, 'port': port ?? this.port, 'connected': connected, 'pairing': connected};

  Future<void> _serve(GatewayPeer peer) async {
    if (peer.alpn == Alpn.control) peer.send({'event': 'hello', 'v': 1, 'name': name, 'port': port, 'grants': ['sms', 'calls'], 'device': {}});
    late String computer;
    final nonce = List.filled(32, 9);
    for (var frame = await peer.next(); frame != null; frame = await peer.next()) {
      asked.add(frame['op'] as String);
      final id = frame['id'];
      switch (frame['op']) {
        case 'info':
          peer.send({'id': id, 'ok': true, 'v': 1, 'product': 'rungic-link', 'name': name, 'phoneId': this.id, 'pairing': true,
                     'phones': ?phones});
        case 'pair.begin':
          computer = sha256.convert(base64.decode(frame['cert'] as String)).toString();
          peer.send({'id': id, 'ok': true, 'nonce': hex.encode(nonce)});
        case 'pair.reveal':
          code = pairCode(hex.decode(this.id), hex.decode(computer), nonce, hex.decode(frame['nonce'] as String));
          await holding?.future;
          peer.send({'id': id, 'ok': true});
        case 'pair.confirm':
          peer.send(agrees
              ? {'id': id, 'ok': true, 'grants': ['sms', 'calls']}
              : {'id': id, 'ok': false, 'error': {'code': 'rejected', 'message': 'not confirmed on the phone'}});
      }
    }
  }
}

/// Phones as main.dart builds them, kept in [folder]'s phones.json.
Phones _stored(Directory folder) {
  final native = QuietNative();
  late final Phones phones;
  return phones = Phones(
    store: PhoneStore(File('${folder.path}/phones.json')),
    newLink: (slot) => PhoneLink(identity: testIdentity(), store: slot, retryDelays: const [Duration(hours: 1)]),
    open: (link, phoneId) => PhoneSession(
      link: link,
      sms: SmsCenter(link, native, label: () => phones.labelFor(link), unmarked: () => phones.unmarked(link)),
      calls: CallCenter(link, native, recents: RecentCalls(null)),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final identities = [for (var i = 0; i < 3; i++) LinkIdentity.generate()];
  late _Phone x70, g100, tablet;

  setUp(() async {
    x70 = await _Phone.start('X70', identities[0]);
    g100 = await _Phone.start('G100S', identities[1]);
    tablet = await _Phone.start('Tablet', identities[2]);
    addTearDown(() => Future.wait([for (final phone in [x70, g100, tablet]) phone.gateway.close()]));
  });

  group('the list in `info`', () {
    // covers: desktop.rungic-link-mac/E1
    test('is read by the contract; missing is empty, an entry with no phone to dial is left out', () {
      Map<String, Object?> info([Object? phones]) => {'name': 'X70', 'phoneId': 'a', 'pairing': true, 'v': 1, 'phones': ?phones};
      expect(PhoneInfo.fromJson(info()).phones, isEmpty);
      expect(PhoneInfo.fromJson(info('two')).phones, isEmpty);
      final [first, second] = PhoneInfo.fromJson(info([
        {'name': 'X70', 'phoneId': 'a', 'port': 47390, 'connected': true, 'pairing': true},
        {'name': 'No port', 'phoneId': 'c', 'connected': true},
        {'name': 'No id', 'port': 47394},
        {'name': 'Bad port', 'phoneId': 'd', 'port': 70000},
        'nothing',
        {'phoneId': 'b', 'port': 47392},
      ])).phones;
      expect((first.name, first.phoneId, first.port, first.connected, first.pairing), ('X70', 'a', 47390, true, true));
      expect((second.name, second.phoneId, second.port, second.connected, second.pairing), ('', 'b', 47392, false, false));
    });

    // covers: desktop.rungic-link-mac/E1
    test('is asked with `info` alone', () async {
      x70.phones = [x70.entry(), g100.entry()];
      final found = await phonesAt(Endpoint('127.0.0.1', x70.port), testIdentity());
      expect([for (final p in found) p.phoneId], [x70.id, g100.id]);
      expect(await phonesAt(Endpoint('127.0.0.1', g100.port), testIdentity()), isEmpty);
      expect(x70.asked, ['info']);
    });

    // covers: desktop.rungic-link-mac/E1
    test('another certificate at the port picked is refused before anything is sent', () async {
      await expectLater(
        PendingPairing.start(Endpoint('127.0.0.1', tablet.port), testIdentity(), name: 'Mac', expect: g100.id),
        throwsA(isA<LinkError>().having((e) => e.code, 'code', 'wrong_phone')),
      );
      expect(tablet.asked, isEmpty);
    });
  });

  group('the pair page', () {
    late Directory folder;
    late Phones phones;
    late Services services;
    setUp(() => folder = Directory.systemTemp.createTempSync('rl-host-'));
    tearDown(() => folder.deleteSync(recursive: true));

    /// Real time for the sockets, then a frame, until [done].
    Future<void> until(WidgetTester tester, bool Function() done, String what) async {
      for (var i = 0; i < 300; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 10));
        if (done()) return;
      }
      fail('never: $what. On the page: ${[for (final w in tester.widgetList<Text>(find.byType(Text))) w.data]}');
    }

    Future<void> untilFound(WidgetTester tester, Finder finder) => until(tester, () => finder.evaluate().isNotEmpty, '$finder');

    /// The page, over [paired] phones already here; an address without a port goes to X70's.
    Future<void> open(WidgetTester tester, {List<_Phone> paired = const [], LinkCapabilities capabilities = LinkCapabilities.macos,
                      List<PhoneAdvert> adverts = const [], VoidCallback? onDone}) async {
      muteNativeChannels();
      await tester.runAsync(() async {
        await PhoneStore(File('${folder.path}/phones.json')).save([
          for (final p in paired) PhoneRecord(id: p.id, name: p.name, addresses: const [PhoneAddress('192.0.2.7', LinkRoute.manual)], port: 47390),
        ], meta: {'version': 2});
        phones = _stored(folder);
        await phones.start();
      });
      final discovery = LanDiscovery();
      services = Services(identity: testIdentity(), native: QuietNative(), discovery: discovery, phones: phones, capabilities: capabilities);
      discovery.adverts.value = adverts;
      await tester.pumpWidget(RungicLinkApp(services: services,
          home: PairPage(services: services, adding: paired.isNotEmpty, onDone: onDone, port: x70.port)));
      await tester.pump();
    }

    Future<void> connect(WidgetTester tester, String address) async {
      await tester.enterText(find.byType(EditableText), address);
      await tester.pump();
      await tester.tap(find.text('连接'));
      await tester.pump();
    }

    /// The page gone, its phones closed.
    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async => phones.dispose());
      await tester.pump(const Duration(seconds: 1));
    }

    String digits(_Phone phone) => '${phone.code!.substring(0, 3)} ${phone.code!.substring(3)}';
    RListRow row(WidgetTester tester, _Phone phone) => tester.widget(find.byKey(ValueKey('host-phone-${phone.id}')));

    // covers: desktop.rungic-link-mac/E1
    testWidgets('no list (one phone, an older gateway): the address is the phone, as before', (tester) async {
      await open(tester);
      await connect(tester, '127.0.0.1');
      await untilFound(tester, find.text('一致'));
      expect(find.text(digits(x70)), findsOneWidget);
      expect(find.text('连接手机'), findsOneWidget);
      expect(x70.asked, ['info', 'info', 'pair.begin', 'pair.reveal'], reason: 'one more `info`, nothing else');
      await tester.tap(find.text('不一致'));
      await tester.pump();
      expect(find.text('用地址连接'), findsOneWidget);
      await close(tester);
    });

    // covers: desktop.rungic-link-mac/E1
    testWidgets('one phone listed is paired with, also when it is another phone than the one asked', (tester) async {
      for (final only in [x70, g100]) {
        x70.phones = [only.entry()];
        await open(tester);
        await connect(tester, '127.0.0.1');
        await untilFound(tester, find.text('一致'));
        expect(find.textContaining('上的手机'), findsNothing);
        expect(find.text(only.name), findsOneWidget);
        expect(find.text(digits(only)), findsOneWidget);
        expect(phones.pairing, isTrue);
        await close(tester);
      }
      expect(x70.asked.where((op) => op == 'pair.begin'), hasLength(1), reason: 'not when the other one was listed');
    });

    // covers: desktop.rungic-link-mac/E1 desktop.rungic-link-mac/E10
    testWidgets('several: listed by name, the one picked shows the digits, and stays paired at its port after a restart', (tester) async {
      for (final can in [LinkCapabilities.macos, LinkCapabilities.android, LinkCapabilities.ios]) {
        x70.phones = [x70.entry(), g100.entry(), tablet.entry(connected: false)];
        x70.asked.clear();
        g100.asked.clear();
        var done = 0;
        await open(tester, paired: [x70], capabilities: can, onDone: () => done++);
        await connect(tester, '127.0.0.1');
        await untilFound(tester, find.text('127.0.0.1 上的手机'));
        expect([for (final w in tester.widgetList<RListRow>(find.byType(RListRow))) w.title], ['X70', 'G100S', 'Tablet']);
        expect([for (final p in [x70, g100, tablet]) row(tester, p).value], ['已添加', null, '没连着网关'], reason: can.platform);
        expect([for (final p in [x70, g100, tablet]) row(tester, p).enabled], [false, true, false]);
        expect([for (final p in [x70, g100, tablet]) row(tester, p).subtitle], [null, null, null]);
        expect(phones.pairing, isFalse, reason: 'nothing is being paired while the person picks');

        // The ones not offered do nothing.
        await tester.tap(find.text('X70'));
        await tester.tap(find.text('Tablet'));
        await tester.pump();
        expect(find.text('127.0.0.1 上的手机'), findsOneWidget);

        await tester.tap(find.text('G100S'));
        await untilFound(tester, find.text('一致'));
        expect(find.text(digits(g100)), findsOneWidget);
        expect(x70.asked, ['info'], reason: 'the other phone hears nothing of it');
        await tester.tap(find.text('一致'));
        await until(tester, () => done == 1 && phones.byId(g100.id)?.link.status == LinkStatus.online, 'paired and connected');
        expect(phones.byId(x70.id)!.link.candidates(), [const Endpoint('192.0.2.7', 47390)], reason: 'as it was');
        await close(tester);

        // Started again: the port picked, not the one typed at, and the phone picked.
        final again = _stored(folder);
        await tester.runAsync(again.start);
        expect(again.sessions.last.link.phone!.id, g100.id);
        expect(again.sessions.last.link.phone!.addresses, [PhoneAddress('127.0.0.1', LinkRoute.manual, port: g100.port)]);
        expect(again.sessions.last.link.candidates(), [Endpoint('127.0.0.1', g100.port)]);
        await tester.runAsync(() async => again.dispose());
      }
    });

    // covers: desktop.rungic-link-mac/E1
    testWidgets('another phone at the port picked is not paired with: said over the list', (tester) async {
      x70.phones = [x70.entry(), g100.entry(port: tablet.port)];
      await open(tester);
      await connect(tester, '127.0.0.1');
      await untilFound(tester, find.text('G100S'));
      await tester.tap(find.text('G100S'));
      await untilFound(tester, find.text('连上的不是同一台手机，没有配对。'));
      expect(find.text('127.0.0.1 上的手机'), findsOneWidget, reason: 'the others can still be picked');
      expect(tablet.asked, isEmpty);
      expect(phones.pairing, isFalse);
      await close(tester);
    });

    // covers: desktop.rungic-link-mac/E1
    testWidgets('不一致, 取消 and a refusal come back to the list; 返回 and the system\'s back to the address', (tester) async {
      x70.phones = [x70.entry(), g100.entry()];
      g100.agrees = false;
      await open(tester);
      await connect(tester, '127.0.0.1');
      await untilFound(tester, find.text('G100S'));
      await tester.tap(find.text('G100S'));
      await untilFound(tester, find.text('不一致'));
      await tester.tap(find.text('不一致'));
      await tester.pump();
      expect(find.text('127.0.0.1 上的手机'), findsOneWidget);

      await tester.tap(find.text('G100S'));
      await untilFound(tester, find.text('一致'));
      await tester.tap(find.text('一致'));
      await untilFound(tester, find.text('手机上选了“不一致”或超时，没有配对。'));
      expect(find.text('127.0.0.1 上的手机'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('返回填地址'));
      await tester.pump();
      expect(find.text('用地址连接'), findsOneWidget);
      expect(find.text('手机上选了“不一致”或超时，没有配对。'), findsNothing);
      expect(find.text('127.0.0.1'), findsOneWidget, reason: 'what was typed is still there');

      await tester.tap(find.text('连接'));
      await untilFound(tester, find.text('127.0.0.1 上的手机'));
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.text('用地址连接'), findsOneWidget);
      await close(tester);
    });

    // covers: desktop.rungic-link-mac/E1
    testWidgets('an address with a port is that phone, never a list', (tester) async {
      g100.phones = [x70.entry(), g100.entry()];
      await open(tester);
      await connect(tester, '127.0.0.1:${g100.port}');
      await untilFound(tester, find.text('一致'));
      expect(find.text(digits(g100)), findsOneWidget);
      expect(g100.asked, ['info', 'pair.begin', 'pair.reveal'], reason: 'as before: not asked first');
      expect(x70.asked, isEmpty);
      await close(tester);
    });

    // covers: desktop.rungic-link-mac/E1
    testWidgets('a phone found on the LAN is that phone, never a list', (tester) async {
      g100.phones = [x70.entry(), g100.entry()];
      await open(tester, adverts: [PhoneAdvert(name: 'G100S', idPrefix: g100.id.substring(0, 16), hosts: const ['127.0.0.1'], port: g100.port)]);
      await tester.tap(find.text('G100S'));
      await untilFound(tester, find.text('一致'));
      expect(find.text(digits(g100)), findsOneWidget);
      expect(g100.asked, ['info', 'pair.begin', 'pair.reveal']);
      await close(tester);
    });

    // covers: desktop.rungic-link-mac/E1
    testWidgets('two phones by one name show their ports', (tester) async {
      x70.phones = [x70.entry(), g100.entry(name: 'X70'), tablet.entry()];
      await open(tester);
      await connect(tester, '127.0.0.1');
      await untilFound(tester, find.text('Tablet'));
      expect([for (final p in [x70, g100, tablet]) row(tester, p).subtitle],
          ['127.0.0.1:${x70.port}', '127.0.0.1:${g100.port}', null]);
      await close(tester);
    });

    // covers: desktop.rungic-link-mac/E1
    testWidgets('nobody at the address: said on the page, as before', (tester) async {
      x70.port;
      await tester.runAsync(x70.gateway.close);
      await open(tester);
      await connect(tester, '127.0.0.1');
      await untilFound(tester, find.textContaining('连不上手机：'));
      expect(find.text('用地址连接'), findsOneWidget);
      expect(phones.pairing, isFalse);
      await close(tester);
    });

    // covers: desktop.rungic-link-mac/E1
    testWidgets('the page left while connecting: the phone is not left showing digits', (tester) async {
      x70.holding = Completer();
      await open(tester);
      await connect(tester, '127.0.0.1');
      await until(tester, () => x70.code != null, 'digits on the phone');
      await tester.pumpWidget(const SizedBox());
      x70.holding!.complete();
      await until(tester, () => x70.gateway.peers.every((p) => p.closed.isCompleted), 'closed');
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  });
}
