import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_surface_kit/remote_surface_kit.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/desktop_page.dart';

import 'support/fake_services.dart';

String _ipv4(int a, int b, int c, int d) => '$a.$b.$c.$d';

const _sessionFixture = <String, Object?>{
  'username': 'rungic',
  'password': 'pw',
  'certSha256': 'abababababababababababababababababababababababababababababababab',
  'width': 1080,
  'height': 2400,
  'scalePercent': 300,
  'state': 'awake',
};

class _FakeRdpController extends SessionSurface implements RdpSessionController {
  @override
  final RemoteCursor cursor = RemoteCursor();

  @override
  Size get remoteSize => const Size(1080, 2400);
  RdpState _state = RdpState.idle;
  bool _clipboardSync = true;
  final pointerEvents = <(int x, int y, int flags, bool withCursor)>[];
  final touchEvents = <(int pointerId, TouchAction action, int x, int y)>[];
  final scancodes = <(int code, bool down)>[];
  bool _canTouch = false;
  bool disconnected = false;

  @override
  bool get canTouch => _canTouch;

  set canTouch(bool value) {
    if (_canTouch == value) return;
    _canTouch = value;
    notifyListeners();
  }

  @override
  RdpState get state => _state;

  @override
  String get error => '';

  @override
  bool get clipboardSync => _clipboardSync;

  @override
  set clipboardSync(bool value) => _clipboardSync = value;

  @override
  int? get textureId => null;

  @override
  ui.Image? get image => null;

  @override
  Future<void> connect({
    required String host,
    required int port,
    required String username,
    required String password,
    String domain = '',
    int width = 1920,
    int height = 1080,
    int desktopScale = 100,
    String usbDevices = '',
    bool audioPlayback = true,
    String drives = '',
    int videoBitrateKbps = 0,
    VideoTransportMode videoTransport = VideoTransportMode.tcp,
    StreamSize streamSize = StreamSize.dynamic,
    bool takeOver = false,
    String? certificatePin,
    bool? preferDirect,
    bool? enableFlutterGpu,
    bool? preferNativeYuv,
    bool? latencyTrace,
  }) async {
    _state = RdpState.connected;
    notifyListeners();
  }

  @override
  Future<void> disconnect() async {
    disconnected = true;
    _state = RdpState.closed;
  }

  @override
  void sendPointer(int x, int y, int flags) {
    cursor.move(Offset(x.toDouble(), y.toDouble()));
    pointerEvents.add((x, y, flags, true));
  }

  @override
  void sendPointerWithoutCursor(int x, int y, int flags) {
    pointerEvents.add((x, y, flags, false));
  }

  @override
  void sendTouch({
    required int pointerId,
    required TouchAction action,
    required int x,
    required int y,
  }) {
    touchEvents.add((pointerId, action, x, y));
  }

  @override
  void sendScancode(int scancode, bool down) => scancodes.add((scancode, down));

  @override
  void sendUnicode(int codeUnit, bool down) {}

  @override
  void dispose() {
    cursor.dispose();
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  group('screenProfileForEndpoint', () {
    test('returns mesh for null endpoint', () {
      expect(screenProfileForEndpoint(null), 'mesh');
    });

    test('returns lan for LinkRoute.lan regardless of host', () {
      expect(screenProfileForEndpoint(const Endpoint('198.51.100.10', 47390, route: LinkRoute.lan)), 'lan');
      expect(screenProfileForEndpoint(const Endpoint('example.com', 47390, route: LinkRoute.lan)), 'lan');
    });

    test('returns mesh for LinkRoute.mesh even with local-network hosts', () {
      expect(screenProfileForEndpoint(Endpoint(_ipv4(192, 168, 1, 20), 47390, route: LinkRoute.mesh)), 'mesh');
      expect(screenProfileForEndpoint(Endpoint(_ipv4(10, 0, 0, 5), 47390, route: LinkRoute.mesh)), 'mesh');
      expect(screenProfileForEndpoint(const Endpoint('phone.local', 47390, route: LinkRoute.mesh)), 'mesh');
    });

    test('LinkRoute.manual classifies RFC 1918 private IPv4 ranges as lan and checks boundaries', () {
      for (final host in [
        _ipv4(10, 0, 0, 1),
        _ipv4(10, 255, 255, 254),
        _ipv4(172, 16, 0, 1),
        _ipv4(172, 24, 5, 6),
        _ipv4(172, 31, 255, 254),
        _ipv4(192, 168, 0, 1),
        _ipv4(192, 168, 255, 254),
      ]) {
        expect(screenProfileForEndpoint(Endpoint(host, 47390)), 'lan', reason: host);
      }

      for (final host in [
        _ipv4(172, 15, 255, 254),
        _ipv4(172, 32, 0, 1),
        _ipv4(192, 167, 1, 1),
        _ipv4(192, 169, 1, 1),
      ]) {
        expect(screenProfileForEndpoint(Endpoint(host, 47390)), 'mesh', reason: host);
      }
    });

    test('LinkRoute.manual classifies RFC 3927 IPv4 link-local as lan', () {
      expect(screenProfileForEndpoint(Endpoint(_ipv4(169, 254, 1, 1), 47390)), 'lan');
      expect(screenProfileForEndpoint(Endpoint(_ipv4(169, 254, 254, 254), 47390)), 'lan');
      expect(screenProfileForEndpoint(Endpoint(_ipv4(169, 253, 1, 1), 47390)), 'mesh');
      expect(screenProfileForEndpoint(Endpoint(_ipv4(169, 255, 1, 1), 47390)), 'mesh');
    });

    test('LinkRoute.manual classifies IPv4/IPv6 loopback and localhost names as lan', () {
      for (final host in [
        _ipv4(127, 0, 0, 1),
        _ipv4(127, 1, 2, 3),
        '::1',
        '[::1]',
        'localhost',
        'LOCALHOST.',
        'sub.localhost',
        'sub.localhost.',
        '  localhost  ',
      ]) {
        expect(screenProfileForEndpoint(Endpoint(host, 47390)), 'lan', reason: host);
      }
      expect(screenProfileForEndpoint(const Endpoint('.localhost', 47390)), 'mesh');
      expect(screenProfileForEndpoint(const Endpoint('..localhost', 47390)), 'mesh');
    });

    test('LinkRoute.manual classifies IPv6 link-local (including zoned) and ULA as lan', () {
      for (final host in [
        'fe80::1',
        '[fe80::1]',
        'fe80::1%wlan0',
        '[fe80::1%wlan0]',
        'febf::1',
        'fc00::1',
        'fd12:3456::1',
        '[fd00::1]',
      ]) {
        expect(screenProfileForEndpoint(Endpoint(host, 47390)), 'lan', reason: host);
      }
      for (final host in ['fec0::1', 'fbff::1', 'fe00::1', '2001:db8::1']) {
        expect(screenProfileForEndpoint(Endpoint(host, 47390)), 'mesh', reason: host);
      }
    });

    test('LinkRoute.manual handles IPv4-mapped IPv6 consistently with IPv4 rules', () {
      expect(screenProfileForEndpoint(Endpoint('::ffff:${_ipv4(192, 168, 1, 20)}', 47390)), 'lan');
      expect(screenProfileForEndpoint(Endpoint('[::ffff:${_ipv4(10, 0, 0, 7)}]', 47390)), 'lan');
      expect(screenProfileForEndpoint(Endpoint('::ffff:${_ipv4(169, 254, 1, 2)}', 47390)), 'lan');
      expect(screenProfileForEndpoint(Endpoint('::ffff:${_ipv4(127, 0, 0, 1)}', 47390)), 'lan');

      expect(screenProfileForEndpoint(Endpoint('::ffff:${_ipv4(100, 64, 0, 1)}', 47390)), 'mesh');
      expect(screenProfileForEndpoint(const Endpoint('::ffff:198.51.100.10', 47390)), 'mesh');
      expect(screenProfileForEndpoint(const Endpoint('::ffff:0.0.0.0', 47390)), 'mesh');
    });

    test('LinkRoute.manual classifies mDNS .local hostnames as lan and rejects malformed ones', () {
      for (final host in ['phone.local', 'PHONE.LOCAL.', 'my-device.local']) {
        expect(screenProfileForEndpoint(Endpoint(host, 47390)), 'lan', reason: host);
      }
      for (final host in ['.local', '..local', 'a..local', 'local', 'phone.local.example.com']) {
        expect(screenProfileForEndpoint(Endpoint(host, 47390)), 'mesh', reason: host);
      }
    });

    test('LinkRoute.manual classifies RFC 6598 CGNAT, unspecified, and public WAN hosts as mesh', () {
      for (final host in [
        _ipv4(100, 64, 0, 1),
        _ipv4(100, 100, 2, 3),
        _ipv4(100, 127, 255, 254),
        '198.51.100.10',
        '203.0.113.5',
        '192.0.2.86',
        '2001:db8::1',
        '0.0.0.0',
        'example.com',
        '',
        '   ',
      ]) {
        expect(screenProfileForEndpoint(Endpoint(host, 47390)), 'mesh', reason: host);
      }
    });

    test('adapts to measured RTT across both manual and mesh routes', () {
      const meshRoute = Endpoint('peer.example.net', 47390, route: LinkRoute.mesh);
      const manualWan = Endpoint('peer.example.net', 47390);
      final manualPrivate = Endpoint(_ipv4(10, 0, 0, 5), 47390);

      expect(screenProfileForEndpoint(meshRoute, rtt: const Duration(milliseconds: 8)), 'lan');
      expect(screenProfileForEndpoint(meshRoute, rtt: lanProfileMaxRtt), 'lan');
      expect(screenProfileForEndpoint(meshRoute, rtt: lanProfileMaxRtt + const Duration(milliseconds: 1)), 'mesh');
      expect(screenProfileForEndpoint(manualWan, rtt: const Duration(milliseconds: 5)), 'lan');
      expect(screenProfileForEndpoint(manualWan, rtt: const Duration(milliseconds: 120)), 'mesh');
      // High RTT on a private-range overlay address downgrades to mesh instead of blindly trusting prefix.
      expect(screenProfileForEndpoint(manualPrivate, rtt: const Duration(milliseconds: 150)), 'mesh');
      expect(screenProfileForEndpoint(manualPrivate, rtt: const Duration(milliseconds: 12)), 'lan');
    });

    test('uses seenOnLan when RTT is unavailable', () {
      const meshRoute = Endpoint('peer.example.net', 47390, route: LinkRoute.mesh);
      const manualWan = Endpoint('peer.example.net', 47390);
      expect(screenProfileForEndpoint(meshRoute, seenOnLan: true), 'lan');
      expect(screenProfileForEndpoint(manualWan, seenOnLan: true), 'lan');
      // Explicit slow RTT still takes precedence over mDNS presence.
      expect(screenProfileForEndpoint(meshRoute, seenOnLan: true, rtt: const Duration(milliseconds: 120)), 'mesh');
    });
  });

  group('DesktopPage._open profile selection', () {
    Future<Map<String, Object?>> openWithEndpoint(
      WidgetTester tester,
      Endpoint endpoint, {
      Duration? rtt,
      List<PhoneAdvert> seenOnLan = const [],
    }) async {
      final services = fakeServices(
        fixtures: {'desktop.session': _sessionFixture},
        capabilities: LinkCapabilities.android,
      );
      (services.link as FakeLink)
        ..endpointNow = endpoint
        ..rttNow = rtt
        ..seenOnLanNow = seenOnLan;
      final controller = _FakeRdpController();

      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        RungicLinkApp(
          services: services,
          home: DesktopPage(
            services: services,
            phone: services.phone,
            screen: 'android',
            controllerFactory: () => controller,
          ),
        ),
      );
      await _settle(tester);

      final link = services.link as FakeLink;
      final sessionReq = link.requests.firstWhere((r) => r.$1 == 'desktop.session').$2;
      await _unmount(tester);
      return sessionReq;
    }

    testWidgets('requests lan profile for manual RFC 1918 endpoint', (tester) async {
      final req = await openWithEndpoint(tester, Endpoint(_ipv4(192, 168, 1, 42), 47390));
      expect(req, {'screen': 'android', 'profile': 'lan'});
    });

    testWidgets('requests mesh profile for manual CGNAT endpoint', (tester) async {
      final req = await openWithEndpoint(tester, Endpoint(_ipv4(100, 64, 0, 9), 47390));
      expect(req, {'screen': 'android', 'profile': 'mesh'});
    });

    testWidgets('requests mesh profile for manual public WAN endpoint', (tester) async {
      final req = await openWithEndpoint(tester, const Endpoint('198.51.100.10', 47390));
      expect(req, {'screen': 'android', 'profile': 'mesh'});
    });

    testWidgets('requests mesh profile for LinkRoute.mesh endpoint', (tester) async {
      final req = await openWithEndpoint(tester, Endpoint(_ipv4(192, 168, 1, 42), 47390, route: LinkRoute.mesh));
      expect(req, {'screen': 'android', 'profile': 'mesh'});
    });

    testWidgets('requests lan profile for LinkRoute.mesh when measured RTT is low', (tester) async {
      final req = await openWithEndpoint(
        tester,
        const Endpoint('peer.example.net', 47390, route: LinkRoute.mesh),
        rtt: const Duration(milliseconds: 8),
      );
      expect(req, {'screen': 'android', 'profile': 'lan'});
    });

    testWidgets('requests lan profile for manual overlay hostname when measured RTT is low', (tester) async {
      final req = await openWithEndpoint(
        tester,
        const Endpoint('peer.example.net', 47390),
        rtt: const Duration(milliseconds: 12),
      );
      expect(req, {'screen': 'android', 'profile': 'lan'});
    });

    testWidgets('requests mesh profile for manual private IP when measured RTT is high', (tester) async {
      final req = await openWithEndpoint(
        tester,
        Endpoint(_ipv4(10, 0, 0, 5), 47390),
        rtt: const Duration(milliseconds: 120),
      );
      expect(req, {'screen': 'android', 'profile': 'mesh'});
    });

    testWidgets('requests lan profile for LinkRoute.mesh when seenOnLan and RTT unavailable', (tester) async {
      final req = await openWithEndpoint(
        tester,
        const Endpoint('peer.example.net', 47390, route: LinkRoute.mesh),
        seenOnLan: const [PhoneAdvert(name: 'Phone', idPrefix: '7c41f09a2be8d355', hosts: ['192.0.2.42'], port: 47390)],
      );
      expect(req, {'screen': 'android', 'profile': 'lan'});
    });

    testWidgets('requests mesh profile when probe times out even with seenOnLan or private IP', (tester) async {
      final req = await openWithEndpoint(
        tester,
        Endpoint(_ipv4(10, 0, 0, 5), 47390),
        rtt: const Duration(milliseconds: 400),
        seenOnLan: const [PhoneAdvert(name: 'Phone', idPrefix: '7c41f09a2be8d355', hosts: ['192.0.2.42'], port: 47390)],
      );
      expect(req, {'screen': 'android', 'profile': 'mesh'});
    });
  });

  group('DesktopPage._androidLive direct touch and cursor suppression', () {
    testWidgets('touchFirst Android client uses directTouch, zoomable false, no cursor overlay, and immediate touch dispatch',
        (tester) async {
      final services = fakeServices(
        fixtures: {'desktop.session': _sessionFixture},
        capabilities: LinkCapabilities.android,
      );
      final controller = _FakeRdpController();

      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        RungicLinkApp(
          services: services,
          home: DesktopPage(
            services: services,
            phone: services.phone,
            screen: 'android',
            controllerFactory: () => controller,
          ),
        ),
      );
      await _settle(tester);

      final sessionFinder = find.byType(SessionView);
      expect(sessionFinder, findsOneWidget);
      final view = tester.widget<SessionView>(sessionFinder);
      expect(view.pointerMode, PointerMode.directTouch);
      expect(view.zoomable, isFalse);
      expect(find.byType(RemoteCursorOverlay), findsNothing);

      final center = tester.getCenter(sessionFinder);
      final gesture = await tester.startGesture(center, kind: PointerDeviceKind.touch);
      await tester.pump();

      expect(controller.pointerEvents.length, 2);
      expect(controller.pointerEvents[0].$3, PointerFlags.move);
      expect(controller.pointerEvents[0].$4, isFalse);
      expect(controller.pointerEvents[1].$3, PointerFlags.button1 | PointerFlags.down);
      expect(controller.pointerEvents[1].$4, isFalse);
      expect(controller.cursor.localMoves, 0);
      expect(controller.cursor.position, isNull);

      final downPos = (controller.pointerEvents[0].$1, controller.pointerEvents[0].$2);

      // Move less than kTouchSlop (18 dp): must dispatch PTR_MOVE immediately without waiting for slop.
      await gesture.moveBy(const Offset(6, 4));
      await tester.pump();

      expect(controller.pointerEvents.length, 3);
      expect(controller.pointerEvents[2].$3, PointerFlags.move);
      expect(controller.pointerEvents[2].$4, isFalse);
      expect((controller.pointerEvents[2].$1, controller.pointerEvents[2].$2), isNot(downPos));
      expect(controller.cursor.localMoves, 0);
      expect(controller.cursor.position, isNull);

      // Hold past TouchGestureTranslator.longPress (500 ms): must not synthesize right click (BUTTON2).
      await tester.pump(const Duration(milliseconds: 600));
      expect(controller.pointerEvents.where((e) => (e.$3 & PointerFlags.button2) != 0), isEmpty);

      // Lift finger: releases BUTTON1 without moving the local cursor.
      await gesture.up();
      await tester.pump();

      expect(controller.pointerEvents.last.$3, PointerFlags.button1);
      expect(controller.pointerEvents.last.$4, isFalse);
      expect(controller.cursor.localMoves, 0);
      expect(controller.cursor.position, isNull);

      await _unmount(tester);
    });

    testWidgets('touchFirst Android client dispatches simultaneous multi-touch via RDPEI when canTouch is true',
        (tester) async {
      final services = fakeServices(
        fixtures: {'desktop.session': _sessionFixture},
        capabilities: LinkCapabilities.android,
      );
      final controller = _FakeRdpController()..canTouch = true;

      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        RungicLinkApp(
          services: services,
          home: DesktopPage(
            services: services,
            phone: services.phone,
            screen: 'android',
            controllerFactory: () => controller,
          ),
        ),
      );
      await _settle(tester);

      final sessionFinder = find.byType(SessionView);
      expect(sessionFinder, findsOneWidget);
      expect(find.byType(RemoteCursorOverlay), findsNothing);

      final center = tester.getCenter(sessionFinder);
      final finger1 = await tester.startGesture(center + const Offset(-40, -60), kind: PointerDeviceKind.touch);
      final finger2 = await tester.startGesture(center + const Offset(40, 60), kind: PointerDeviceKind.touch);
      await tester.pump();

      expect(controller.pointerEvents, isEmpty);
      expect(controller.touchEvents, hasLength(2));
      expect(controller.touchEvents.map((e) => e.$2), everyElement(TouchAction.down));
      final ids = controller.touchEvents.map((e) => e.$1).toSet();
      expect(ids, hasLength(2));

      await finger1.moveBy(const Offset(-12, -16));
      await finger2.moveBy(const Offset(12, 16));
      await tester.pump();

      expect(controller.touchEvents.where((e) => e.$2 == TouchAction.move), hasLength(2));

      await finger1.up();
      await finger2.up();
      await tester.pump();

      expect(controller.touchEvents.where((e) => e.$2 == TouchAction.up), hasLength(2));
      expect(controller.pointerEvents, isEmpty);
      expect(controller.cursor.localMoves, 0);
      expect(controller.cursor.position, isNull);

      await _unmount(tester);
    });

    testWidgets('desktop macOS client keeps PointerMode.touch, zoomable true, and RemoteCursorOverlay', (tester) async {
      final services = fakeServices(
        fixtures: {'desktop.session': _sessionFixture},
        capabilities: LinkCapabilities.macos,
      );
      final controller = _FakeRdpController();

      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        RungicLinkApp(
          services: services,
          home: DesktopPage(
            services: services,
            phone: services.phone,
            screen: 'android',
            controllerFactory: () => controller,
          ),
        ),
      );
      await _settle(tester);

      final sessionFinder = find.byType(SessionView);
      expect(sessionFinder, findsOneWidget);
      final view = tester.widget<SessionView>(sessionFinder);
      expect(view.pointerMode, PointerMode.touch);
      expect(view.zoomable, isTrue);
      expect(find.byType(RemoteCursorOverlay), findsOneWidget);

      await _unmount(tester);
    });

    testWidgets('Linux desktop screen remains unchanged on touchFirst Android client', (tester) async {
      final services = fakeServices(
        fixtures: {'desktop.session': _sessionFixture},
        capabilities: LinkCapabilities.android,
      );
      final controller = _FakeRdpController();

      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        RungicLinkApp(
          services: services,
          home: DesktopPage(
            services: services,
            phone: services.phone,
            screen: 'desktop',
            controllerFactory: () => controller,
          ),
        ),
      );
      await _settle(tester);

      final view = tester.widget<SessionView>(find.byType(SessionView));
      expect(view.pointerMode, PointerMode.touch);
      expect(view.zoomable, isTrue);
      expect(find.byType(RemoteCursorOverlay), findsOneWidget);

      await _unmount(tester);
    });
  });
}
