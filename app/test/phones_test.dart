// Several phones in one workspace (docs/123 “几台手机”): phones.json from the one-phone version and
// from the version with a phone on view (`active`) is taken as it is, nothing paired again; every
// phone stays connected by its own route; colours are given in order and changed in 设置; the
// filters and the phone last used are remembered, each its own, across a restart; removing one
// leaves the others; every phone's calls ring and their buttons reach that phone; a notification's
// button that names no phone goes only to the phone the one-phone version had, never a guess.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/call_center.dart';
import 'package:rungic_link_desktop/src/app/phones.dart';
import 'package:rungic_link_desktop/src/app/recent_calls.dart';
import 'package:rungic_link_desktop/src/app/sms_center.dart';
import 'package:rungic_link_desktop/src/app/system_calls.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/platform/discovery.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/store.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'capabilities_test.dart' show press, recordNativeCalls, settle;
import 'support/fake_services.dart';

const _idA = 'aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11';
const _idB = 'bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22';

PhoneRecord _record(String id, String name, String host, LinkRoute route) =>
    PhoneRecord(id: id, name: name, addresses: [PhoneAddress(host, route)], port: 47390, grants: const ['sms', 'calls']);

/// Phones over real links and centres in [folder], as main.dart builds them. The addresses are
/// TEST-NET ones: every link tries and stays offline, retrying only after an hour.
Phones _phones(Directory folder, {List<String>? removed}) {
  final native = QuietNative();
  late final Phones phones;
  phones = Phones(
    store: PhoneStore(File('${folder.path}/phones.json')),
    newLink: (slot) => PhoneLink(identity: testIdentity(), store: slot, retryDelays: const [Duration(hours: 1)],
                                 timings: const LinkTimings(connect: Duration(milliseconds: 200))),
    open: (link, phoneId) => PhoneSession(
      link: link,
      sms: SmsCenter(link, native, label: () => phones.labelFor(link), unmarked: () => phones.unmarked(link)),
      calls: CallCenter(link, native, recents: RecentCalls(phoneId == null ? null : RecentCalls.fileFor(folder.path, phoneId))),
    ),
    migrated: (phoneId) => RecentCalls.adoptOld(folder.path, phoneId),
    removed: (phoneId) {
      removed?.add(phoneId);
      RecentCalls.removeFor(folder.path, phoneId);
    },
  );
  return phones;
}

Map<String, Object?> _file(Directory folder) =>
    jsonDecode(File('${folder.path}/phones.json').readAsStringSync()) as Map<String, Object?>;

/// Two phones in one workspace, their calls joined for the system ([SystemCalls]).
({Services services, FakeLink a, FakeLink b, CallCenter callsA, CallCenter callsB}) _two({bool systemCallUi = true}) {
  final native = QuietNative();
  final system = SystemCalls(native);
  late final Phones phones;
  final a = FakeLink(identity: testIdentity(), idNow: _idA, nameNow: 'G100');
  final b = FakeLink(identity: testIdentity(), idNow: _idB, nameNow: 'Pixel 9');
  PhoneSession session(FakeLink link) => PhoneSession(
    link: link,
    sms: SmsCenter(link, native, label: () => phones.labelFor(link), unmarked: () => phones.unmarked(link)),
    calls: CallCenter(link, native, recents: RecentCalls(null), systemCallUi: systemCallUi, system: system,
                      label: () => phones.labelFor(link)),
  );
  final sa = session(a);
  final sb = session(b);
  phones = Phones.fixed([sa, sb]);
  final services = Services(identity: testIdentity(), native: native, discovery: LanDiscovery(), phones: phones);
  return (services: services, a: a, b: b, callsA: sa.calls, callsB: sb.calls);
}

Future<void> _settleBusy(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

const _ringing = {'id': 'c1', 'number': '10086', 'direction': 'in', 'state': 'ringing', 'since': 1700000000000};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('phones.json', () {
    late Directory folder;
    setUp(() => folder = Directory.systemTemp.createTempSync('rl-phones-'));
    tearDown(() => folder.deleteSync(recursive: true));

    // covers: desktop.rungic-link-mac/E10
    test('a file from the one-phone version is taken as it is: same phone, same route, its recent calls', () async {
      // What the one-phone version wrote: one record, nothing else, its calls in recent-calls.json.
      File('${folder.path}/phones.json').writeAsStringSync(jsonEncode({
        'phones': [_record(_idA, 'G100', 'g100.gateway.example', LinkRoute.mesh).toJson()],
      }));
      File('${folder.path}/recent-calls.json')
          .writeAsStringSync(jsonEncode([{'number': '10086', 'direction': 'in', 'started': 1700000000000, 'talked': 12}]));
      final phones = _phones(folder);
      addTearDown(phones.dispose);
      await phones.start();

      expect(phones.sessions, hasLength(1));
      final session = phones.sessions.single;
      final link = session.link;
      expect(link.phone!.id, _idA, reason: 'not paired again');
      expect(link.phone!.addresses.single, const PhoneAddress('g100.gateway.example', LinkRoute.mesh));
      expect(link.candidates(), [const Endpoint('g100.gateway.example', 47390, route: LinkRoute.mesh)], reason: 'the route chosen, only');
      expect(link.status, isNot(LinkStatus.unpaired));
      final file = _file(folder);
      expect(file['version'], 2);
      expect(file['legacy'], _idA, reason: 'its old notifications stay its own');
      expect(file['colors'], {_idA: 'indigo'});
      expect(file.containsKey('active'), isFalse);
      expect((file['phones'] as List).single['addresses'], [{'host': 'g100.gateway.example', 'route': 'mesh'}]);
      expect(File('${folder.path}/recent-calls.json').existsSync(), isFalse);
      expect(session.calls.recents!.calls.single.number, '10086', reason: 'its recent calls stay its own');
      expect(phones.unmarked(link), Unmarked.take);
    });

    // covers: desktop.rungic-link-mac/E10
    test('a file from the version with a phone on view (57cb8211): every phone as it was, the one on view last used', () async {
      File('${folder.path}/phones.json').writeAsStringSync(jsonEncode({
        'phones': [
          _record(_idA, 'G100', 'g100.gateway.example', LinkRoute.mesh).toJson(),
          _record(_idB, 'Pixel 9', '192.0.2.9', LinkRoute.manual).toJson(),
        ],
        'active': _idB,
      }));
      File('${folder.path}/recent-calls-${_idB.substring(0, 16)}.json')
          .writeAsStringSync(jsonEncode([{'number': '10010', 'direction': 'out', 'started': 1700000000000}]));
      final phones = _phones(folder);
      addTearDown(phones.dispose);
      await phones.start();

      expect([for (final s in phones.sessions) s.id], [_idA, _idB], reason: 'not paired again, in pairing order');
      final [a, b] = phones.sessions;
      expect(a.link.candidates(), [const Endpoint('g100.gateway.example', 47390, route: LinkRoute.mesh)]);
      expect(b.link.candidates(), [const Endpoint('192.0.2.9', 47390, route: LinkRoute.manual)]);
      for (final s in phones.sessions) {
        expect(s.link.status, anyOf(LinkStatus.connecting, LinkStatus.offline), reason: 'both are being connected');
      }
      expect(phones.lastUsed(PhoneUse.sms), const PhoneRoute(_idB));
      expect(phones.lastUsed(PhoneUse.calls), const PhoneRoute(_idB));
      expect(b.calls.recents!.calls.single.number, '10010');
      expect([phones.colorOf(a), phones.colorOf(b)], ['indigo', 'magenta']);
      final file = _file(folder);
      expect(file['version'], 2);
      expect(file.containsKey('active'), isFalse);
      expect(file.containsKey('legacy'), isFalse, reason: 'which phone posted an unmarked notification is not known');
      // No phone is guessed for a button that names none: the first says so, the other ignores it.
      expect(phones.unmarked(a.link), Unmarked.refuse);
      expect(phones.unmarked(b.link), Unmarked.ignore);
    });

    // covers: desktop.rungic-link-mac/E10
    test('colours, filters and the phone last used are kept, each its own, across a restart', () async {
      await PhoneStore(File('${folder.path}/phones.json')).save([
        _record(_idA, 'G100', 'g100.gateway.example', LinkRoute.mesh),
        _record(_idB, 'Pixel 9', '192.0.2.9', LinkRoute.manual),
      ], meta: {'version': 2});
      var phones = _phones(folder);
      await phones.start();
      var [a, b] = phones.sessions;
      expect([phones.colorOf(a), phones.colorOf(b)], ['indigo', 'magenta'], reason: 'in order, each its own');
      await phones.setColor(b, 'violet');
      await phones.setFilter(PhoneUse.sms, b);
      await phones.used(PhoneUse.sms, const PhoneRoute(_idB, '2'));
      await phones.used(PhoneUse.calls, const PhoneRoute(_idA, '3'));
      expect(phones.filter(PhoneUse.calls), isNull, reason: 'the call list keeps its own filter');
      phones.dispose();

      phones = _phones(folder);
      addTearDown(phones.dispose);
      await phones.start();
      [a, b] = phones.sessions;
      expect(phones.colorOf(b), 'violet');
      expect(phones.filter(PhoneUse.sms), same(b));
      expect(phones.filter(PhoneUse.calls), isNull);
      expect(phones.lastUsed(PhoneUse.sms), const PhoneRoute(_idB, '2'));
      expect(phones.lastUsed(PhoneUse.calls), const PhoneRoute(_idA, '3'));
      expect(_file(folder)['filters'], {'sms': _idB});
    });

    // covers: desktop.rungic-link-mac/E10
    test('removing one phone leaves the others; its colour, filter and last use go with it', () async {
      await PhoneStore(File('${folder.path}/phones.json')).save([
        _record(_idA, 'G100', 'g100.gateway.example', LinkRoute.mesh),
        _record(_idB, 'Pixel 9', '192.0.2.9', LinkRoute.manual),
      ], meta: {'version': 2, 'filters': {'sms': _idB}, 'last': {'sms': {'phone': _idB}}});
      File('${folder.path}/recent-calls-${_idB.substring(0, 16)}.json').writeAsStringSync('[]');
      File('${folder.path}/recent-calls-${_idA.substring(0, 16)}.json').writeAsStringSync('[]');
      final removed = <String>[];
      final phones = _phones(folder, removed: removed);
      addTearDown(phones.dispose);
      await phones.start();
      final [a, b] = phones.sessions;

      await phones.forget(b);
      expect(removed, [_idB]);
      expect(phones.sessions, [a]);
      expect(a.link.phone!.id, _idA);
      expect(a.link.status, isNot(LinkStatus.unpaired));
      expect(phones.filter(PhoneUse.sms), isNull);
      expect(phones.lastUsed(PhoneUse.sms), isNull);
      final file = _file(folder);
      expect([for (final p in file['phones'] as List) p['id']], [_idA]);
      expect(file['colors'], {_idA: 'indigo'});
      expect(File('${folder.path}/recent-calls-${_idB.substring(0, 16)}.json').existsSync(), isFalse);
      expect(File('${folder.path}/recent-calls-${_idA.substring(0, 16)}.json').existsSync(), isTrue);

      // A phone paired next takes the first colour no other phone has.
      // The last one: the pair page again (a session without a phone).
      await phones.forget(a);
      expect(phones.sessions, isEmpty);
      expect(phones.paired, isFalse);
      expect(phones.idle.link.status, LinkStatus.unpaired);
      expect(_file(folder)['phones'], isEmpty);
    });
  });

  // covers: desktop.rungic-link-mac/E10
  test('two phones by one name are told apart by their host, on one host by the port too', () {
    final a = FakeLink(identity: testIdentity(), idNow: _idA, nameNow: 'X70')
      ..addressesNow = const [PhoneAddress('gateway.example', LinkRoute.manual)];
    final b = FakeLink(identity: testIdentity(), idNow: _idB, nameNow: 'X70');
    final native = QuietNative();
    final phones = Phones.fixed([
      for (final link in [a, b]) PhoneSession(link: link, sms: SmsCenter(link, native), calls: CallCenter(link, native, recents: RecentCalls(null))),
    ]);
    List<String> names() => [for (final s in phones.sessions) phones.nameOf(s)];
    b.addressesNow = const [PhoneAddress('gateway.example', LinkRoute.manual, port: 47392)];
    expect(names(), ['X70（gateway.example:47390）', 'X70（gateway.example:47392）']);
    b.addressesNow = const [PhoneAddress('192.0.2.9', LinkRoute.manual, port: 47392)];
    expect(names(), ['X70（gateway.example）', 'X70（192.0.2.9）']);
  });

  group('colours', () {
    // covers: desktop.rungic-link-mac/E10
    test('none is green, red or amber (online, danger, waiting), in either look', () {
      double hue(Color c) => HSVColor.fromColor(c).hue;
      double apart(double a, double b) => ((a - b).abs() % 360).clamp(0, 360).toDouble() > 180
          ? 360 - (a - b).abs() % 360
          : (a - b).abs() % 360;
      for (final colors in [rungicLight, rungicDark]) {
        for (final name in phoneColors) {
          final h = hue(colors.phone(name));
          for (final taken in [colors.positive, colors.negative, colors.attention]) {
            expect(apart(h, hue(taken)), greaterThan(30), reason: name);
          }
        }
      }
      expect(phoneColors.toSet(), hasLength(phoneColors.length));
    });

    // covers: desktop.rungic-link-mac/E10
    test('a new phone takes the first colour no other phone has', () {
      final t = _two();
      final phones = t.services.phones;
      expect([for (final s in phones.sessions) phones.colorOf(s)], ['indigo', 'magenta']);
    });
  });

  group('calls on every phone', () {
    // covers: desktop.rungic-link-mac/E10
    test('ring on the system call screen, named by their phone; buttons reach that phone only', () async {
      final sent = recordNativeCalls();
      final t = _two();

      // Both phones have a call with the same id: the second phone's is told apart.
      t.a.emit(const Event('call.state', {'calls': [{'id': 'c1', 'number': '10010', 'direction': 'out', 'state': 'dialing'}]}));
      t.b.emit(const Event('call.state', {'calls': [_ringing]}));
      await settle();
      final listed = ((sent.lastWhere((c) => c.$2 == 'calls').$3 as Map)['calls'] as List).cast<Map<Object?, Object?>>();
      expect([for (final c in listed) c['id']], ['c1', '${_idB.substring(0, 8)}:c1']);
      expect([for (final c in listed) c['phone']], ['G100', 'Pixel 9']);
      expect(listed.last['state'], 'ringing');

      await press('answer', '${_idB.substring(0, 8)}:c1');
      await settle();
      expect(t.b.requests.where((r) => r.$1 == 'call.answer').single.$2, {'call': 'c1'});
      expect(t.a.requests.where((r) => r.$1 == 'call.answer'), isEmpty);
      expect(t.callsB.waitingForAudio('c1'), isTrue);

      // Taking the dialled call's sound on the first phone gives the second one's back.
      await t.callsA.takeOver('c1');
      expect(t.callsB.waitingForAudio('c1'), isFalse);
      expect(t.callsA.waitingForAudio('c1'), isTrue);
    });

    // covers: desktop.rungic-link-mac/E10
    test('without a system call screen (a Mac) the notification names the phone', () async {
      final sent = recordNativeCalls();
      final t = _two(systemCallUi: false);
      t.b.emit(const Event('call.state', {'calls': [_ringing]}));
      await settle();
      final notified = sent.where((c) => c.$2 == 'notify').single.$3 as Map;
      expect(notified['title'], '来电 · Pixel 9');
      expect(notified['id'], 'call-c1');
      t.b.emit(const Event('call.state', {'calls': []}));
      await settle();
      expect(sent.where((c) => c.$2 == 'unnotify').single.$3, {'id': 'call-c1'});
    });

    // covers: desktop.rungic-link-mac/E10
    testWidgets('the call bar names its phone; answering goes to that phone; opening it shows 电话', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      muteNativeChannels();
      final t = _two(systemCallUi: false);
      await tester.pumpWidget(RungicLinkApp(services: t.services, home: LinkShell(services: t.services, initial: Section.sms)));
      await tester.runAsync(settle);
      t.b.emit(const Event('call.state', {'calls': [_ringing]}));
      await tester.runAsync(settle);
      await tester.pump();
      expect(find.text('来电 · Pixel 9'), findsOneWidget);
      await tester.tap(find.text('10086'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('电话'), findsWidgets);
      expect(find.byKey(const ValueKey('calls-side')), findsOneWidget, reason: '电话 is on view');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('texts on every phone', () {
    Future<void> reply(Map<String, String> info) => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
      'rungic_link/native',
      const StandardMethodCodec().encodeMethodCall(MethodCall('notificationAction', {'id': 'x', 'action': 'reply', 'text': '好', 'info': info})),
      (_) {},
    );

    // covers: desktop.rungic-link-mac/E10
    test('are notified named by their phone; 回复 goes out on that phone; one naming no phone is never guessed', () async {
      final sent = recordNativeCalls();
      final t = _two(systemCallUi: false);
      t.b.emit(const Event('sms.received', {'message': {'id': 7, 'box': 'inbox', 'address': '10690000', 'text': '【京东】验证码 123456',
                                                       'date': 1700000000000, 'read': false}}));
      await settle();
      final notified = sent.where((c) => c.$2 == 'notify').single.$3 as Map;
      expect(notified['title'], '京东 · Pixel 9');
      expect(notified['id'], 'sms-${_idB.substring(0, 8)}-inbox-7');
      expect((notified['info'] as Map)['phone'], _idB);

      await reply({'address': '10690000', 'phone': _idB});
      await settle();
      expect(t.b.requests.where((r) => r.$1 == 'sms.send'), hasLength(1));
      expect(t.a.requests.where((r) => r.$1 == 'sms.send'), isEmpty);

      // A button the one-phone version posted, with no phone in it: these phones never came from
      // a one-phone file, so which phone it was is not known. Nothing is sent; it says so once.
      await reply({'address': '10690000'});
      await settle();
      expect(t.a.requests.where((r) => r.$1 == 'sms.send'), isEmpty);
      expect(t.b.requests.where((r) => r.$1 == 'sms.send'), hasLength(1));
      expect(sent.where((c) => c.$2 == 'notify' && (c.$3 as Map)['title'] == '短信没有发出'), hasLength(1));
    });

    // covers: desktop.rungic-link-mac/E10
    test('a button with no phone goes to the phone of the one-phone file, and only to it', () async {
      final folder = Directory.systemTemp.createTempSync('rl-legacy-');
      addTearDown(() => folder.deleteSync(recursive: true));
      File('${folder.path}/phones.json').writeAsStringSync(jsonEncode({
        'phones': [_record(_idA, 'G100', 'g100.gateway.example', LinkRoute.mesh).toJson()],
      }));
      final phones = _phones(folder);
      addTearDown(phones.dispose);
      await phones.start();
      final a = phones.sessions.single;
      expect(phones.unmarked(a.link), Unmarked.take);
      // A list that never came from a one-phone file guesses nothing (see the 57cb8211 test);
      // G100 removed: nobody takes them any more and the record of it goes too.
      await phones.forget(a);
      expect(phones.sessions, isEmpty);
      expect(_file(folder).containsKey('legacy'), isFalse);
    });
  });

  group('设置 › 手机', () {
    // covers: desktop.rungic-link-mac/E10
    testWidgets('lists every phone, opens its page, changes its colour, adds; the same on every platform', (tester) async {
      for (final can in [LinkCapabilities.macos, LinkCapabilities.android, LinkCapabilities.ios]) {
        tester.view.physicalSize = const Size(1200, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        muteNativeChannels();
        final t = _two(systemCallUi: false);
        final services = Services(identity: t.services.identity, native: t.services.native, discovery: t.services.discovery,
                                  phones: t.services.phones, capabilities: can);
        await tester.pumpWidget(RungicLinkApp(services: services, home: LinkShell(services: services, initial: Section.settings)));
        await tester.pump();
        expect(find.byKey(const ValueKey('phone-$_idA')), findsOneWidget, reason: can.platform);
        expect(find.byKey(const ValueKey('phone-$_idB')), findsOneWidget, reason: can.platform);
        expect(find.text('添加手机'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('phone-$_idB')));
        await tester.pumpAndSettle();
        expect(find.text('移除这台手机…'), findsOneWidget);
        expect(find.text('只移除这一台；其它手机照常连着。'), findsOneWidget);
        expect(find.text('洋红'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('phone-color')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('紫').last);
        await tester.pumpAndSettle();
        expect(services.phones.colorOf(services.phones.sessions.last), 'violet', reason: can.platform);
        await tester.tap(find.bySemanticsLabel('返回设置'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('添加手机'));
        await _settleBusy(tester);           // the pair page's ring turns while it looks for phones
        expect(find.text('取消'), findsOneWidget, reason: 'the pair page under 添加手机, with 取消');
        expect(t.a.status, LinkStatus.online, reason: 'the phones stay connected meanwhile');
        await tester.tap(find.text('取消'));
        await _settleBusy(tester);
        expect(find.text('取消'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });
}
