// SPDX-License-Identifier: MIT
// Two phones in one workspace for widget tests and renders (docs/123 “几台手机”), as the design
// shows them: G100 (on the LAN, two SIMs: 中国电信 and 中国移动) and Pixel 9 (at a typed address,
// over a VPN say; one SIM: 中国联通), each with its own texts, calls and recent calls, over FakeLinks.

import 'dart:convert';
import 'dart:io';

import 'package:rungic_link_desktop/src/app/call_center.dart';
import 'package:rungic_link_desktop/src/app/phones.dart';
import 'package:rungic_link_desktop/src/app/recent_calls.dart';
import 'package:rungic_link_desktop/src/app/sms_center.dart';
import 'package:rungic_link_desktop/src/app/system_calls.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/platform/discovery.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/store.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';

import 'fake_services.dart';

/// The people who text and call in the design, by obviously fake numbers (138 0000 000x); the
/// rest are services.
const mumNumber = '+86 138 0000 0000';
const friendNumber = '+86 138 0000 0001';
const colleagueNumber = '+86 138 0000 0002';
const landline = '021 0000 0000';

const idG100 = 'aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11';
const idPixel = 'bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22';

const g100Device = DeviceStatus(battery: 76, charging: true, network: 'wifi', sims: [
  Sim(subscription: 1, label: '中国电信', defaultSms: true, defaultVoice: true),
  Sim(subscription: 3, label: '中国移动'),
]);
const pixelDevice = DeviceStatus(battery: 54, charging: false, network: 'cellular', sims: [
  Sim(subscription: 2, label: '中国联通', defaultSms: true, defaultVoice: true),
]);

/// A text: [minutes] before [now], on SIM [sub].
Map<String, Object?> text(DateTime now, Object id, String address, String body, int minutes,
        {bool incoming = true, int? sub, bool read = true, String? contact}) => {
  'id': id, 'address': address, 'text': body, 'date': now.subtract(Duration(minutes: minutes)).millisecondsSinceEpoch,
  'box': incoming ? 'inbox' : 'sent', 'read': read, 'subscription': ?sub, 'contact': ?contact,
};

Map<String, Object?> thread(Map<String, Object?> last, {int unread = 0, String? contact}) =>
    {'address': last['address'], 'count': 3, 'unread': unread, 'last': last, 'contact': ?contact};

/// What each phone answers: its conversations, one conversation's messages, its SIMs.
Map<String, Object?>? Function(String op, Map<String, Object?> params) g100Answers(DateTime now) {
  final threads = [
    thread(text(now, 1, '95338', '【顺丰速运】您的快件已到达丰巢柜，取件码 528114。', 9, sub: 3, read: false), unread: 1),
    thread(text(now, 2, '95555', '【招商银行】您账户 2871 于 12月23日 09:51 入账 1,000.00 元。', 38, sub: 1)),
    thread(text(now, 3, friendNumber, '去，我六点半下班。', 60 * 20, sub: 1)),
    thread(text(now, 4, '10086', '【中国移动】您本月套餐内通用流量已使用 80%，剩余 4.1 GB。', 60 * 48, sub: 3)),
  ];
  return (op, params) => switch (op) {
    'sms.threads' => {'threads': threads},
    'sms.list' => {
      'messages': [
        if (params['address'] == friendNumber) ...[
          text(now, 30, friendNumber, '下班一起吃饭？', 60 * 20 + 8, incoming: false),
          text(now, 3, friendNumber, '去，我六点半下班。', 60 * 20, sub: 1),
        ] else
          for (final t in threads)
            if (t['address'] == params['address']) t['last'] as Map<String, Object?>,
      ],
    },
    'call.status' => {'calls': const [], 'accounts': const [{'id': '1', 'label': '中国电信'}, {'id': '3', 'label': '中国移动'}]},
    'desktop.screens' => {'screens': const [{'id': 'desktop'}, {'id': 'android', 'state': 'awake'}]},
    _ => null,
  };
}

Map<String, Object?>? Function(String op, Map<String, Object?> params) pixelAnswers(DateTime now) {
  final threads = [
    thread(text(now, 11, mumNumber, '晚上回来吃饭吗？', 22, sub: 2, read: false, contact: '妈妈'), unread: 2, contact: '妈妈'),
    thread(text(now, 12, colleagueNumber, '好的，明天见', 60, sub: 2, contact: '同事'), contact: '同事'),
    thread(text(now, 13, '10010', '【中国联通】您本月套餐内通用流量已使用 80%。', 60 * 24, sub: 2)),
  ];
  return (op, params) => switch (op) {
    'sms.threads' => {'threads': threads},
    'sms.list' => {
      'messages': [
        if (params['address'] == mumNumber) ...[
          text(now, 20, mumNumber, '今天降温了，出门多穿点。', 60 * 2 + 18, sub: 2, contact: '妈妈'),
          text(now, 21, mumNumber, '知道了，你们也是', 60 * 2 + 10, incoming: false),
          text(now, 22, mumNumber, '周末回来吗？', 23, sub: 2, contact: '妈妈'),
          text(now, 11, mumNumber, '晚上回来吃饭吗？', 22, sub: 2, contact: '妈妈'),
        ] else
          for (final t in threads)
            if (t['address'] == params['address']) t['last'] as Map<String, Object?>,
      ],
    },
    'call.status' => {'calls': const [], 'accounts': const [{'id': '2', 'label': '中国联通'}]},
    'desktop.screens' => {'screens': const [{'id': 'desktop'}, {'id': 'android', 'state': 'awake'}]},
    _ => null,
  };
}

/// Recent calls of each phone, newest first.
List<RecentCall> g100Recents(DateTime now) => [
  RecentCall(number: landline, direction: CallDirection.incoming, started: now.subtract(const Duration(minutes: 50)),
             talked: const Duration(minutes: 3, seconds: 12)),
  RecentCall(number: '95555', direction: CallDirection.outgoing, started: now.subtract(const Duration(hours: 26)),
             talked: const Duration(minutes: 1, seconds: 40)),
];
List<RecentCall> pixelRecents(DateTime now) => [
  RecentCall(number: mumNumber, direction: CallDirection.incoming, started: now.subtract(const Duration(minutes: 18))),
  RecentCall(number: colleagueNumber, direction: CallDirection.outgoing, started: now.subtract(const Duration(hours: 25)),
             talked: const Duration(minutes: 12)),
];

/// A recent-calls list in memory holding [calls].
RecentCalls recentsOf(List<RecentCall> calls) {
  final file = File('${Directory.systemTemp.createTempSync('rl-recents-').path}/recent-calls.json')
    ..writeAsStringSync(jsonEncode([for (final c in calls) c.toJson()]));
  return RecentCalls(file);
}

typedef TwoPhones = ({Services services, FakeLink g100, FakeLink pixel, PhoneSession a, PhoneSession b});

/// G100 and Pixel 9 as main.dart joins them (their calls for the system's call screen too).
TwoPhones twoPhones({
  LinkCapabilities capabilities = LinkCapabilities.macos,
  bool systemCallUi = false,
  LinkStatus pixelStatus = LinkStatus.online,
  DateTime? now,
  PhoneRoute? lastSms,
  PhoneRoute? lastCall,
}) {
  muteNativeChannels();
  final at = now ?? DateTime.now();
  final native = QuietNative();
  final system = SystemCalls(native);
  late final Phones phones;
  final g100 = FakeLink(identity: testIdentity(), idNow: idG100, nameNow: 'G100', deviceNow: g100Device)
    ..answer = g100Answers(at);
  final pixel = FakeLink(identity: testIdentity(), idNow: idPixel, nameNow: 'Pixel 9', deviceNow: pixelDevice, statusNow: pixelStatus)
    ..answer = pixelAnswers(at)
    ..addressesNow = const [PhoneAddress('198.51.100.31', LinkRoute.manual)]
    ..endpointNow = const Endpoint('198.51.100.31', 47390, route: LinkRoute.manual);
  PhoneSession session(FakeLink link, List<RecentCall> recents) {
    final calls = CallCenter(link, native, recents: recentsOf(recents), systemCallUi: systemCallUi, system: system,
                             label: () => phones.labelFor(link));
    system.add(calls);
    return PhoneSession(
      link: link,
      sms: SmsCenter(link, native, label: () => phones.labelFor(link), unmarked: () => phones.unmarked(link)),
      calls: calls,
    );
  }
  final a = session(g100, g100Recents(at));
  final b = session(pixel, pixelRecents(at));
  phones = Phones.fixed([a, b], lastSms: lastSms, lastCall: lastCall);
  return (
    services: Services(identity: testIdentity(), native: native, discovery: LanDiscovery(), phones: phones, capabilities: capabilities),
    g100: g100,
    pixel: pixel,
    a: a,
    b: b,
  );
}

/// Every phone reads its texts and SIMs (what the pages do when they open).
Future<void> loadBoth(TwoPhones t) async {
  for (final s in [t.a, t.b]) {
    if (s.link.status != LinkStatus.online) {
      // An offline phone keeps what it read before (its list and every conversation).
      (s.link as FakeLink).statusNow = LinkStatus.online;
      await s.sms.refresh();
      await s.calls.refresh();
      for (final t in s.sms.threads) {
        await s.sms.open(t.address);
      }
      (s.link as FakeLink).setStatus(LinkStatus.offline);
      continue;
    }
    await s.sms.refresh();
    await s.calls.refresh();
  }
}
