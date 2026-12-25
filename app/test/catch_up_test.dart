// SPDX-License-Identifier: MIT
// What this device shows of the phone is asked for again when the phone can be reached again and when
// the person comes back to the app (2026-12-25: a phone went back to its gateway after a break, and the
// texts and calls here stayed as they were before it).
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/call_center.dart';
import 'package:rungic_link_desktop/src/app/sms_center.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/identity.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/store.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';

import 'support/fake_gateway.dart';
import 'support/fake_services.dart';

Map<String, Object?> _text(int id, String text) =>
    {'id': id, 'address': '10086', 'text': text, 'date': 1766484000000 + id * 60000, 'box': 'inbox', 'read': id == 1, 'subscription': 1};

Future<void> _until(bool Function() condition, {Duration timeout = const Duration(seconds: 10)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) throw StateError('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

int _asked(FakeLink link, String op) => link.requests.where((r) => r.$1 == op).length;

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  // covers: desktop.rungic-link-gateway-mode/E4
  test('网关模式: the phone back at its gateway brings the texts, an open conversation and the calls up to date', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    muteNativeChannels();
    final phone = LinkIdentity.generate(), computer = LinkIdentity.generate();
    var up = true;
    var texts = [_text(1, '早')];
    var calls = <Map<String, Object?>>[];
    final ops = <String>[];
    final server = await FakeGateway.start(phone, trusted: [computer], onConnection: (peer) async {
      peer.send({'event': 'hello', 'v': 1, 'name': 'X70', 'port': 47390, 'grants': ['sms', 'calls'],
                 'device': const <String, Object?>{}, 'phoneLink': {'state': 'up', 'via': 'usb', 'since': 1766484000000, 'host': '127.0.0.1'}});
      await peer.forEach((frame) {
        final op = frame['op']! as String;
        ops.add(op);
        peer.send({'id': frame['id'], if (!up) ...{'ok': false, 'error': {'code': 'unavailable', 'message': 'the phone is not connected'}}
          else ...{'ok': true, ...switch (op) {
            'sms.threads' => {'threads': [{'address': '10086', 'last': texts.last, 'count': texts.length, 'unread': 0}]},
            'sms.list' => {'messages': texts},
            'call.status' => {'calls': calls, 'accounts': const <Object?>[]},
            _ => const <String, Object?>{},
          }}});
      });
    });
    addTearDown(server.close);
    void phoneLink(String state) {
      up = state == 'up';
      server.peers.single.send({'event': 'phone.link', 'state': state, 'via': up ? 'usb' : null, 'since': 1766484000000, 'host': null});
    }

    final folder = await Directory.systemTemp.createTemp('rungic-catch-up-test-');
    addTearDown(() => folder.delete(recursive: true));
    final store = PhoneStore(File('${folder.path}/phones.json'));
    await store.save([PhoneRecord(id: phone.id, name: 'X70', addresses: const [PhoneAddress('127.0.0.1', LinkRoute.manual)], port: server.port)]);
    final link = PhoneLink(identity: computer, store: store);
    final native = QuietNative();
    final sms = SmsCenter(link, native), center = CallCenter(link, native);
    addTearDown(() {
      sms.dispose();
      center.dispose();
      link.dispose();
    });
    await link.start();
    await _until(() => sms.threads.isNotEmpty);
    await sms.open('10086');
    expect(sms.conversations['10086']!.map((m) => m.text), ['早']);

    phoneLink('down');
    await _until(() => link.gatewayLink?.up == false);
    texts = [_text(1, '早'), _text(2, '断开时收到的')];
    calls = [{'id': 'c1', 'number': '10010', 'state': 'active', 'direction': 'incoming'}];
    ops.clear();
    phoneLink('up');
    await _until(() => sms.threads.single.last.id == 2 && sms.conversations['10086']!.length == 2 && center.calls.isNotEmpty,
                 timeout: const Duration(seconds: 3));
    expect(link.status, LinkStatus.online, reason: 'this device stayed connected to the gateway');
    expect(ops, isNot(contains('sms.read')), reason: 'nobody has looked at it yet');
    expect(ops.where((op) => op == 'sms.threads'), hasLength(1), reason: 'asked once');
  });

  // covers: desktop.rungic-link-gateway-mode/E4
  testWidgets('网关模式: the phone back at its gateway: its screens are asked for again, once', (tester) async {
    final services = fakeServices(fixtures: const {'desktop.screens': {'screens': [{'id': 'android', 'state': 'awake'}]},
                                                   'call.status': {'calls': <Object?>[], 'accounts': <Object?>[]}});
    final link = services.link as FakeLink..gatewayNow = const GatewayLink(up: true);
    await tester.pumpWidget(RungicLinkApp(services: services, home: LinkShell(services: services, initial: Section.desktop)));
    await _frames(tester);
    expect(_asked(link, 'desktop.screens'), 1);
    for (final up in [false, true]) {
      link.gatewayNow = GatewayLink(up: up);
      link.setStatus(LinkStatus.online);
      await _frames(tester);
      expect(_asked(link, 'desktop.screens'), up ? 2 : 1);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  // covers: desktop.rungic-link-android-client/E9
  testWidgets('back in the app: a connected phone is asked again, one that is not is tried at once', (tester) async {
    void become(List<AppLifecycleState> states) => states.forEach(tester.binding.handleAppLifecycleStateChanged);
    become([AppLifecycleState.resumed]);
    final services = fakeServices(fixtures: const {'sms.threads': {'threads': <Object?>[]}, 'call.status': {'calls': <Object?>[], 'accounts': <Object?>[]}});
    final link = services.link as FakeLink;
    await tester.pumpWidget(RungicLinkApp(services: services, home: LinkShell(services: services, initial: Section.sms)));
    await _frames(tester);
    Future<void> awayAndBack() async {
      become([AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
      link.requests.clear();
      link.connectsAsked = 0;
      become([AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
      await _frames(tester);
    }

    await awayAndBack();
    expect(_asked(link, 'sms.threads'), 1);
    expect(_asked(link, 'call.status'), 1);

    link.setStatus(LinkStatus.offline);
    await awayAndBack();
    expect(link.connectsAsked, greaterThan(0));
    expect(link.requests, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
