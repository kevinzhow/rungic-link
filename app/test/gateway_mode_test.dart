// SPDX-License-Identifier: MIT
// 网关模式 (docs/123 §10): a gateway on another host that the phone dials out to reports its link to
// the phone in `hello` (phoneLink) and `phone.link`; the phone's line and the notice say so. A G100
// gateway never sends it, and nothing changes there.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/identity.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/store.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';
import 'support/fake_gateway.dart';

final phone = LinkIdentity.generate();
final computer = LinkIdentity.generate();

Future<FakeGateway> gateway(Map<String, Object?>? phoneLink) async {
  final server = await FakeGateway.start(phone, trusted: [computer], onConnection: (peer) async {
    peer.send({'event': 'hello', 'v': 1, 'name': 'X70', 'port': 47390, 'grants': ['sms', 'calls'],
               'device': {'battery': 97, 'network': 'wifi'}, 'phoneLink': ?phoneLink});
    await peer.forEach((frame) {});
  });
  addTearDown(server.close);
  return server;
}

Future<PhoneLink> connected(FakeGateway server, String host) async {
  final folder = await Directory.systemTemp.createTemp('rungic-gateway-mode-test-');
  addTearDown(() => folder.delete(recursive: true));
  final store = PhoneStore(File('${folder.path}/phones.json'));
  await store.save([PhoneRecord(id: phone.id, name: 'X70', addresses: [PhoneAddress(host, LinkRoute.manual)],
                                port: server.port)]);
  final link = PhoneLink(identity: computer, store: store, retryDelays: const [Duration(milliseconds: 100)]);
  addTearDown(link.dispose);
  await link.start();
  await until(() => link.status == LinkStatus.online);
  return link;
}

Future<void> until(bool Function() condition, {Duration timeout = const Duration(seconds: 10)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) throw StateError('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  // covers: desktop.rungic-link-gateway-mode/E4
  test('phoneLink in hello and phone.link: the line says 经 the host, and when the phone is not connected', () async {
    final server = await gateway({'state': 'up', 'via': 'wifi', 'since': 1766484000000, 'host': '192.0.2.23'});
    final link = await connected(server, '127.0.0.1');
    expect(link.gatewayLink?.up, isTrue);
    expect(link.gatewayLink?.via, 'wifi');
    expect(statusLine(link), '经 127.0.0.1 · 电量 97% · Wi-Fi');
    expect(OfflineNotice.gatewayDown(link), isNull);

    final down = DateTime.now().subtract(const Duration(minutes: 4));
    for (final peer in server.peers) {
      peer.send({'event': 'phone.link', 'state': 'down', 'via': null, 'since': down.millisecondsSinceEpoch, 'host': null});
    }
    await until(() => link.gatewayLink?.up == false);
    expect(statusLine(link), '经 127.0.0.1 · X70 没连上 127.0.0.1');
    expect(OfflineNotice.gatewayDown(link), startsWith('X70 和 127.0.0.1 断开 4 分钟了：短信、电话、通话声音都停着'));
    expect(OfflineNotice.gatewayDown(link), endsWith('或者插回 127.0.0.1，就会自己恢复。'));
  });

  // covers: desktop.rungic-link-gateway-mode/E4
  test('a G100 gateway sends no phoneLink: the line and the notice are as before', () async {
    final server = await gateway(null);
    final link = await connected(server, '127.0.0.1');
    expect(link.gatewayLink, isNull);
    expect(statusLine(link), '填写的地址 · 电量 97% · Wi-Fi');
    expect(OfflineNotice.gatewayDown(link), isNull);
  });

  // covers: desktop.rungic-link-gateway-mode/E4
  test('phoneLink is read leniently', () {
    expect(GatewayLink.fromJson({'state': 'up', 'via': 'usb'}).via, 'usb');
    expect(GatewayLink.fromJson({'state': 'down'}).up, isFalse);
    expect(GatewayLink.maybe('nonsense'), isNull);
  });
}
