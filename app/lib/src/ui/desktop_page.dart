import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:remote_surface_kit/remote_surface_kit.dart';
import 'package:rungic_ui/rungic_ui.dart';

import '../app/android_device.dart';
import '../app/android_keyboard.dart';
import '../app/phones.dart';
import '../app/remote_desktop.dart';
import '../protocol/connection.dart';
import '../protocol/models.dart';
import '../protocol/phone_link.dart';
import '../protocol/streams.dart';
import '../protocol/wire.dart';
import 'android_screen.dart';
import 'app.dart';
import 'phone_look.dart';
import 'shell.dart' show gatewayHost;

bool _isLocalIpv4(List<int> b) {
  if (b.length != 4) return false;
  // Loopback (RFC 1122).
  if (b[0] == 127) return true;
  // Private-use IPv4 (RFC 1918).
  if (b[0] == 10) return true;
  if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return true;
  if (b[0] == 192 && b[1] == 168) return true;
  // Link-local IPv4 (RFC 3927).
  if (b[0] == 169 && b[1] == 254) return true;
  return false;
}

bool _isLocalIpv6(InternetAddress ip) {
  if (ip.isLoopback) return true;
  final b = ip.rawAddress;
  if (b.length != 16) return false;
  // Link-local IPv6 (RFC 4291, fe80::/10).
  if (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) return true;
  // Unique local IPv6 (RFC 4193, fc00::/7).
  if ((b[0] & 0xfe) == 0xfc) return true;
  // IPv4-mapped IPv6 (RFC 4291, ::ffff:0:0/96).
  var mapped = b[10] == 0xff && b[11] == 0xff;
  for (var i = 0; mapped && i < 10; i++) {
    if (b[i] != 0) mapped = false;
  }
  if (mapped) return _isLocalIpv4(b.sublist(12, 16));
  return false;
}

/// Whether [host] identifies a local-network address or mDNS/loopback hostname,
/// excluding RFC 6598 CGNAT, unspecified addresses, and public WAN hosts.
bool isLocalNetworkHost(String host) {
  var trimmed = host.trim();
  if (trimmed.isEmpty) return false;
  if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
    trimmed = trimmed.substring(1, trimmed.length - 1);
  }
  if (trimmed.isEmpty) return false;
  final dnsName = (trimmed.endsWith('.') ? trimmed.substring(0, trimmed.length - 1) : trimmed).toLowerCase();
  if (dnsName == 'localhost' ||
      (dnsName.endsWith('.localhost') && !dnsName.startsWith('.') && !dnsName.contains('..'))) {
    return true;
  }
  if (dnsName.endsWith('.local') &&
      dnsName.length > '.local'.length &&
      !dnsName.startsWith('.') &&
      !dnsName.contains('..')) {
    return true;
  }
  final zone = trimmed.indexOf('%');
  final addr = zone >= 0 && trimmed.contains(':') ? trimmed.substring(0, zone) : trimmed;
  final ip = InternetAddress.tryParse(addr);
  if (ip == null) return false;
  if (ip.type == InternetAddressType.IPv4) return _isLocalIpv4(ip.rawAddress);
  if (ip.type == InternetAddressType.IPv6) return _isLocalIpv6(ip);
  return false;
}

/// Control-link RTT ceiling for the high-rate `lan` Android screen profile.
const lanProfileMaxRtt = Duration(milliseconds: 40);

/// Android screen stream profile (`lan` or `mesh`) for [endpoint].
///
/// Direct LAN discovery always uses `lan`. For typed or overlay routes, a measured control-link
/// [rtt] decides adaptively (`<= lanProfileMaxRtt` uses `lan` regardless of hostname or address
/// prefix; higher RTT uses `mesh`). Without a measurement, same-LAN mDNS presence ([seenOnLan])
/// selects `lan`, falling back to [isLocalNetworkHost] for `LinkRoute.manual`.
String screenProfileForEndpoint(Endpoint? endpoint, {bool seenOnLan = false, Duration? rtt}) {
  if (endpoint == null) return 'mesh';
  if (endpoint.route == LinkRoute.lan) return 'lan';
  if (rtt != null) return rtt <= lanProfileMaxRtt ? 'lan' : 'mesh';
  if (seenOnLan) return 'lan';
  return switch (endpoint.route) {
    LinkRoute.lan => 'lan',
    LinkRoute.mesh => 'mesh',
    LinkRoute.manual => isLocalNetworkHost(endpoint.host) ? 'lan' : 'mesh',
  };
}

/// One phone's remote screen (docs/123 §5.4, §7), the body of its tab in 远程桌面
/// ([DesktopSection]): `desktop.session` gives the RDP login and the Host certificate's
/// fingerprint, a loopback port carries the RDP bytes over `rl-rdp/1`, and RemoteSurfaceKit's
/// session engine and view do the rest. [screen]: the Linux desktop (`desktop`) or Android's own
/// screen for a computer allowed it (`android`; docs/124: a second Host on the phone passes
/// scrcpy's picture through). The session lives as long as its tab; while the tab is not on view
/// ([shown] false) the picture is not mounted but the session stays connected, so going back to it
/// shows it live at once. Several are live at once, on every platform.
///
/// Android asleep: a card, not an old picture, with 唤醒并查看; locked with a PIN: a bar over the
/// picture whose 输入密码 types it as for the Linux desktop (`desktop.unlock`). Android's screen
/// also gets the emulator's side bar and shortcuts, the Mac's input method, two-way clipboard, file
/// drop and the files panel while it is on view (docs/124 §7).
class DesktopPage extends StatefulWidget {
  const DesktopPage({
    required this.services,
    required this.phone,
    this.screen = 'desktop',
    this.shown = true,
    @visibleForTesting this.controllerFactory,
    super.key,
  });

  final Services services;
  final PhoneSession phone;

  /// `desktop` (the Linux desktop) or `android`.
  final String screen;

  /// Its tab is the one on view, in 远程桌面 on view.
  final bool shown;

  @visibleForTesting
  final RdpSessionController Function()? controllerFactory;

  @override
  State<DesktopPage> createState() => _DesktopPageState();
}

enum _Phase { starting, live, locked, asleep, failed }

class _DesktopPageState extends State<DesktopPage> {
  RdpSessionController? _controller;
  RdpBridge? _bridge;
  _Phase _phase = _Phase.starting;
  late final String _screen = widget.screen;
  String? _androidState;
  String _problem = '';
  StreamSubscription<Event>? _events;
  LockScreenTyping? _typing;
  final _lockFocus = FocusNode(debugLabel: 'lock screen PIN');

  // Android's screen while live (docs/124 §7).
  AndroidDevice? _device;
  AndroidKeyboard? _keyboard;

  /// The on-screen keyboard's keys on the Linux desktop (touch devices), made with the session.
  AndroidKeyboard? _desktopKeyboard;
  ClipboardSync? _clipboard;
  Transfers? _transfers;
  StreamSubscription<List<String>>? _drops;
  bool _filesOpen = false;
  final _input = GlobalKey<AndroidInputState>();

  /// Touch-first: the keyboard for Android's picture is open (the toolbar's 键盘).
  bool _keyboardOpen = false;

  @override
  void initState() {
    super.initState();
    _seeThrough(1);
    _events = widget.phone.link.events.listen(_event);
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  /// Counts this page in RungicFrame.seeThrough when its picture lies below Flutter's; after the
  /// frame, since the frame is an ancestor being built (or the tree is locked, in dispose).
  void _seeThrough(int by) {
    if (!widget.services.capabilities.videoBelow) return;
    scheduleMicrotask(() => RungicFrame.seeThrough.value += by);
  }

  /// `screens.state` (docs/124): Android went to sleep, locked or woke while it may be on view.
  void _event(Event event) {
    if (event.name != 'screens.state' || !mounted) return;
    for (final s in (event.body['screens'] as List? ?? const []).whereType<Map<Object?, Object?>>()) {
      if (s['id'] != 'android' || s['state'] is! String) continue;
      final state = s['state'] as String;
      setState(() => _androidState = state);
      if (_screen == 'android' && state == 'asleep' && _phase == _Phase.live) {
        _close();
        setState(() => _phase = _Phase.asleep);
      }
    }
  }

  @override
  void dispose() {
    _seeThrough(-1);
    unawaited(_events?.cancel());
    _close();
    _lockFocus.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    setState(() => _phase = _Phase.starting);
    try {
      final RdpSessionController controller;
      try {
        controller = _controller ??= (widget.controllerFactory?.call() ?? RdpSessionController())..addListener(_sessionChanged);
      } on Object catch (e) {
        throw LinkError('unavailable', '远程桌面引擎没有打包进这个应用（$e）');
      }
      final screen = _screen;
      // Android's clipboard goes through scrcpy's own messages (§7.3), not the RDP mirror.
      controller.clipboardSync = screen != 'android';
      // Android's picture size and rate adapt to the live path (docs/124 §7 profile):
      // direct LAN routes take `lan` at once; typed/overlay routes probe control-link RTT so
      // low-latency peer paths get full rate while high-RTT relays stay on `mesh`.
      String? profile;
      if (screen == 'android') {
        final link = widget.phone.link;
        final endpoint = link.endpoint;
        final rtt = endpoint != null && endpoint.route != LinkRoute.lan ? await link.measureRtt() : null;
        if (!mounted || screen != _screen) return;
        final currentEndpoint = link.endpoint;
        final effectiveRtt = currentEndpoint == endpoint ? rtt : null;
        profile = screenProfileForEndpoint(currentEndpoint, seenOnLan: link.seenOnLan.isNotEmpty, rtt: effectiveRtt);
      }
      final session = DesktopSession.fromJson(await widget.phone.link.request('desktop.session', {
        'screen': screen,
        'profile': ?profile,
      }));
      if (!mounted || screen != _screen) return;
      if (screen == 'android') setState(() => _androidState = session.state);
      final bridge = _bridge ??= await RdpBridge.start(widget.phone.link.openStream, screen: screen, profile: profile);
      if (!mounted || screen != _screen) return;
      await connectDesktop(controller, port: bridge.port, session: session);
    } on Object catch (e) {
      if (!mounted) return;
      if (e is LinkError && e.reason == 'locked') {
        _typePin();
        return;
      }
      setState(() {
        _phase = _Phase.failed;
        _problem = e is LinkError && e.message.isNotEmpty ? e.message : '$e';
      });
    }
  }

  /// The phone shows its PIN entry: the PIN is typed here and goes to it key by key (§5.4).
  void _typePin() {
    _close();
    setState(() {
      _phase = _Phase.locked;
      _typing = LockScreenTyping(widget.phone.link.request);
    });
    _lockFocus.requestFocus();
  }

  /// 唤醒并查看: opening Android's screen wakes it (the phone's scrcpy server turns the screen on).
  void _wake() {
    setState(() => _androidState = null);
    _open();
  }

  KeyEventResult _lockKey(FocusNode node, KeyEvent event) {
    final typing = _typing;
    final key = LockScreenTyping.keyFor(event);
    if (typing == null || key == null) return KeyEventResult.ignored;
    final unlocked = typing.type(key);
    setState(() {});
    unawaited(unlocked.then((open) {
      if (open && mounted && _typing == typing) {
        _typing = null;
        _open();
      } else if (mounted) {
        setState(() {});
      }
    }, onError: (Object e) {
      if (!mounted || _typing != typing) return;
      setState(() {
        _typing = null;
        _phase = _Phase.failed;
        _problem = e is LinkError && e.message.isNotEmpty ? e.message : '$e';
      });
    }));
    return KeyEventResult.handled;
  }

  void _sessionChanged() {
    final controller = _controller;
    if (controller == null || !mounted) return;
    setState(() {
      switch (controller.state) {
        case RdpState.connected:
          _phase = _Phase.live;
          if (_screen == 'android') _startAndroid(controller);
        case RdpState.error || RdpState.closed:
          _phase = _Phase.failed;
          _problem = controller.error.isEmpty ? '远程桌面已断开' : controller.error;
        case RdpState.idle || RdpState.connecting:
          break;
      }
    });
  }

  void _startAndroid(RdpSessionController controller) {
    if (_device != null) return;
    final link = widget.phone.link;
    final native = widget.services.native;
    final device = _device = LinkAndroidDevice(
      surface: controller,
      request: link.request,
      events: link.events,
      open: link.openStream,
    );
    _keyboard = AndroidKeyboard(
      scancode: controller.sendScancode,
      androidKey: (key, down) => device.key(key, down: down),
      command: _command,
    );
    _clipboard = ClipboardSync(device, native.pasteboard);
    unawaited(_clipboard!.start());
    _transfers ??= Transfers(device, downloads: _downloads, onChange: () {
      if (mounted) setState(() {});
    });
    if (widget.services.capabilities.fileDrop) {
      _drops = native.droppedFiles.listen((paths) => _transfers!.drop(paths));
      unawaited(native.setDropTarget(true));
    }
  }

  void _stopAndroid() {
    if (_device == null) return;
    _device = null;
    _keyboard = null;
    unawaited(_clipboard?.stop());
    _clipboard = null;
    unawaited(_drops?.cancel());
    _drops = null;
    final native = widget.services.native;
    final can = widget.services.capabilities;
    if (can.fileDrop) unawaited(native.setDropTarget(false));
    if (can.keyCapture) unawaited(native.setKeyCapture(false));
    _keyboardOpen = false;
  }

  static Future<Directory> _downloads() async =>
      await getDownloadsDirectory() ?? Directory('${Platform.environment['HOME']}/Downloads');

  void _command(AndroidCommand command) {
    final device = _device;
    if (device == null) return;
    switch (command) {
      case AndroidCommand.rotate:
        unawaited(device.rotate().catchError((Object _) {}));   // not on view any more: nothing to turn
      case AndroidCommand.paste:
        unawaited(_paste());
    }
  }

  /// ⌘V: this Mac's clipboard is pasted on the phone; without text here, Ctrl+V pastes the phone's own.
  Future<void> _paste() async {
    final clipboard = _clipboard;
    final controller = _controller;
    var pasted = false;
    try {
      pasted = clipboard != null && await clipboard.paste();
    } on Object {
      pasted = false;
    }
    if (pasted || controller == null || controller != _controller) return;
    for (final (code, down) in const [
      (Scancodes.controlLeft, true), (Scancodes.keyV, true), (Scancodes.keyV, false), (Scancodes.controlLeft, false),
    ]) {
      controller.sendScancode(code, down);
    }
  }

  /// Text the Mac's input method committed: RDP Unicode events, UTF-16 units in order.
  void _typeText(String text) {
    final controller = _controller;
    if (controller == null) return;
    for (final unit in text.codeUnits) {
      controller
        ..sendUnicode(unit, true)
        ..sendUnicode(unit, false);
    }
  }

  void _close() {
    _stopAndroid();
    _desktopKeyboard?.releaseAll();
    _desktopKeyboard = null;
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      controller.removeListener(_sessionChanged);
      unawaited(controller.disconnect().whenComplete(controller.dispose));
    }
    unawaited(_bridge?.close());
    _bridge = null;
  }

  /// Android's screen with the toolbar beside it (at the bottom in a compact window, touch-sized),
  /// the files panel beside the picture (over it when compact) and the transfers under it.
  Widget _androidLive() {
    final native = widget.services.native;
    final can = widget.services.capabilities;
    final transfers = _transfers;
    final compact = RungicWidth.of(context) == RungicWidth.compact;
    final picture = Stack(
      fit: StackFit.expand,
      children: [
        AndroidInput(
          key: _input,
          keyboard: _keyboard!,
          onText: _typeText,
          autofocus: !can.touchFirst,
          focusOnTap: !can.touchFirst,
          onFocusChange: (focused) {
            if (can.keyCapture) unawaited(native.setKeyCapture(focused));
            if (mounted && focused != _keyboardOpen) setState(() => _keyboardOpen = focused);
          },
          child: SessionView(
            key: ValueKey(_screen),
            controller: _controller!,
            pointerMode: can.touchFirst ? PointerMode.directTouch : PointerMode.touch,
            zoomable: !can.touchFirst,
            autofocus: false,
            canRequestFocus: false,
          ),
        ),
        if (can.fileDrop)
          ValueListenableBuilder<bool>(
            valueListenable: native.dragging,
            builder: (context, dragging, _) => dragging ? const DropHint() : const SizedBox.shrink(),
          ),
      ],
    );
    final toolbar = AndroidToolbar(
      device: _device!,
      onRotate: () => _command(AndroidCommand.rotate),
      onFiles: () => setState(() => _filesOpen = !_filesOpen),
      filesOpen: _filesOpen,
      axis: compact ? Axis.horizontal : Axis.vertical,
      shortcuts: can.keyCapture,
      onKeyboard: can.touchFirst ? () => _input.currentState?.toggleKeyboard() : null,
      keyboardOpen: _keyboardOpen,
    );
    final files = _filesOpen && transfers != null
        ? FilesPanel(
            device: _device!,
            transfers: transfers,
            saveLabel: can.saveTo,
            onClose: () => setState(() => _filesOpen = false),
          )
        : null;
    final c = RungicTheme.of(context).colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_androidState == 'locked') _lockedNotice(),
        Expanded(
          child: compact
              ? Stack(
                  fit: StackFit.expand,
                  children: [
                    picture,
                    if (files != null) ColoredBox(color: c.background, child: files),
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: picture),
                    toolbar,
                    if (files != null) SizedBox(width: RungicTokens.drawerWidth, child: files),
                  ],
                ),
        ),
        if (compact) toolbar,
        if (transfers != null && transfers.items.isNotEmpty)
          TransferBar(
            transfers: transfers,
            onReveal: can.revealFiles ? (file) => unawaited(native.revealFile(file.path)) : null,
            revealLabel: can.reveal,
          ),
      ],
    );
  }

  /// The phone's desktop where fingers are the pointer (LinkCapabilities.touchFirst): the finger
  /// is the cursor, as on the phone itself (the desktop is a phone's, made for touch), and the
  /// keyboard is on the screen, opened from the bar under the picture; its text goes as RDP Unicode,
  /// Enter and the keys it sends as keys (scancodes).
  Widget _desktopTouch() {
    final controller = _controller!;
    final keyboard = _desktopKeyboard ??= AndroidKeyboard(
      scancode: controller.sendScancode,
      androidKey: (_, _) {},                        // no Android keys on the Linux desktop
      command: (_) {},
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: AndroidInput(
            key: _input,
            keyboard: keyboard,
            onText: _typeDesktop,
            autofocus: false,
            focusOnTap: false,
            onFocusChange: (focused) {
              if (mounted && focused != _keyboardOpen) setState(() => _keyboardOpen = focused);
            },
            child: SessionView(
              key: ValueKey(_screen),
              controller: controller,
              pointerMode: PointerMode.touch,
              autofocus: false,
              canRequestFocus: false,
            ),
          ),
        ),
        KeyboardBar(open: _keyboardOpen, onToggle: () => _input.currentState?.toggleKeyboard()),
      ],
    );
  }

  /// The on-screen keyboard's text on the desktop: a new line is the Enter key, the rest Unicode.
  void _typeDesktop(String text) {
    final controller = _controller;
    if (controller == null) return;
    final lines = text.split('\n');
    for (var i = 0; i < lines.length; i++) {
      if (i > 0) {
        controller
          ..sendScancode(Scancodes.enter, true)
          ..sendScancode(Scancodes.enter, false);
      }
      _typeText(lines[i]);
    }
  }

  Widget _lockedNotice() => Padding(
    padding: const EdgeInsets.fromLTRB(RungicTokens.spaceL, 0, RungicTokens.spaceL, RungicTokens.spaceS),
    child: RNotice(
      'Android 已锁定：在键盘上输入密码，或在手机上解锁',
      tone: RTone.attention,
      action: RPillButton(label: '输入密码', compact: true, onPressed: _typePin),
    ),
  );

  /// The tab's body; nothing while the tab is not on view (the session stays). In the main
  /// window's REdgeFrame, so the system's bars stay and an edge swipe on the picture is never
  /// taken by the system first; 返回 / Home keep working as everywhere else (docs/123 “边到边”).
  @override
  Widget build(BuildContext context) {
    if (!widget.shown) return const SizedBox.shrink();
    return switch (_phase) {
      _Phase.live when _screen == 'android' && _keyboard != null => _androidLive(),
      _Phase.live when _screen != 'android' && widget.services.capabilities.touchFirst => _desktopTouch(),
      _Phase.live => Column(
        children: [
          if (_screen == 'android' && _androidState == 'locked') _lockedNotice(),
          Expanded(
            child: SessionView(
              key: ValueKey(_screen),
              controller: _controller!,
              pointerMode: _screen == 'android'
                  ? (widget.services.capabilities.touchFirst ? PointerMode.directTouch : PointerMode.touch)
                  : PointerMode.trackpad,
              zoomable: !(_screen == 'android' && widget.services.capabilities.touchFirst),
            ),
          ),
        ],
      ),
      _Phase.asleep => REmptyState(
        icon: 'eye-off',
        message: 'Android 已休眠',
        action: RPrimaryButton(label: '唤醒并查看', onPressed: _wake),
      ),
      _Phase.starting => const REmptyState(busy: true, message: '正在打开远程桌面…'),
      _Phase.locked => Focus(
        focusNode: _lockFocus,
        autofocus: true,
        onKeyEvent: _lockKey,
        child: REmptyState(
          icon: 'key',
          message: '手机已锁屏，直接在键盘上输入密码',
          detail: '${'●' * (_typing?.digits ?? 0)}${(_typing?.digits ?? 0) > 0 ? '\n' : ''}回车解锁，退格删除',
          action: RSecondaryButton(label: '已在手机上解锁', onPressed: _open),
        ),
      ),
      _Phase.failed => REmptyState(
        icon: 'alert',
        message: '没有打开远程桌面',
        detail: _problem,
        action: RPrimaryButton(label: '再试一次', onPressed: _open),
      ),
    };
  }
}

String _screenName(String id) => switch (id) {
  'android' => 'Android',
  'desktop' => '手机的桌面',
  _ => id,
};

/// The grants of which a phone allows one for 远程桌面: the Linux desktop with `desktop`, Android's
/// own screen with `android` (docs/124 §3), each alone. A 网关模式 gateway on a computer without
/// rungic-remote offers only `android` (docs/123 §10); `desktop.screens` lists what the grants open.
const screenGrants = ['desktop', 'android'];

/// Why a paired phone offers no screen to open here, from what the protocol says: the link's state,
/// the grants (`hello`'s, the record's before one), 网关模式's `phoneLink` (docs/123 §10) and what
/// `desktop.screens` answered (docs/123 §5.4).
enum NoScreens {
  /// Not connected, or still connecting: nothing can be asked.
  offline,

  /// The phone has allowed this device neither `desktop` nor `android`, or `desktop.screens` came
  /// back `not_granted`. Allowed on the phone: in Rungic's 设置 › 连接电脑 (docs/123 “手机上的配对页”);
  /// in 网关模式 when Rungic 助手 confirms a pairing (its 「Android 画面」, docs/123 §5.4).
  notAllowed,

  /// No screen to give, allowed or not: a 网关模式 gateway from before it gave Android's screen
  /// (docs/123 §10) refuses it to a device allowed `android` (it wanted `desktop`, which it never
  /// offers), or the phone listed none.
  notYet,
}

/// The reason known before asking `desktop.screens`; null when it can be asked.
NoScreens? noScreensBefore(PhoneLink link) {
  if (link.status != LinkStatus.online) return NoScreens.offline;
  if (!screenGrants.any(link.grants.contains)) return NoScreens.notAllowed;
  return null;
}

NoScreens _notGranted(PhoneLink link) =>
    link.gatewayLink != null && link.grants.contains('android') ? NoScreens.notYet : NoScreens.notAllowed;

/// An open remote screen: whose, which, and the key that keeps its session across rebuilds.
class _Tab {
  _Tab(this.phone, this.screen) : key = GlobalKey(debugLabel: 'desktop ${phone.id} $screen');

  final PhoneSession phone;
  final String screen;
  final GlobalKey key;

  bool same(PhoneSession p, String s) => identical(phone, p) && screen == s;
}

/// 远程桌面 in the main window (docs/123 “几台手机”): every paired phone under its mark, with its
/// screens or one line saying why it has none ([NoScreens]), and the ones open. Several can be open
/// at once, from any phones; they are tabs above the picture (RDesktopTab: the phone's dot,
/// “phone · screen”, ×). 回到列表 leaves them connected; only a tab's × disconnects it. The same on
/// every platform.
class DesktopSection extends StatefulWidget {
  const DesktopSection({required this.services, this.shown = true, super.key});

  final Services services;

  /// 远程桌面 is the section on view (the pictures show only then).
  final bool shown;

  @override
  State<DesktopSection> createState() => DesktopSectionState();
}

class DesktopSectionState extends State<DesktopSection> {
  final _tabs = <_Tab>[];

  /// The tab on view; null: the list.
  int? _current;

  /// The phones asked `desktop.screens` on this connection, and whether the phone could be reached
  /// (PhoneLink.reachable) then; [PhoneSession.screens] keeps the answer.
  final _listed = <PhoneSession, bool>{};

  /// What `desktop.screens` said instead of screens (`not_granted`, an empty list), by phone.
  final _answered = <PhoneSession, NoScreens>{};

  Phones get _phones => widget.services.phones;

  /// The app is away (another app, the launcher): the edges are the system's meanwhile.
  late final AppLifecycleListener _away;
  bool _hidden = false;

  /// What the picture was last said to have: the screen's edges ([_edges]), or null (nothing said).
  bool? _edgesTaken;

  @override
  void initState() {
    super.initState();
    _phones.activity.addListener(_phonesChanged);
    _phones.addListener(_phonesChanged);
    _away = AppLifecycleListener(
      onHide: () => _edges(hidden: true),
      onResume: () => _edges(hidden: false),
    );
    _phonesChanged();
  }

  @override
  void didUpdateWidget(DesktopSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.shown != widget.shown) _edges();
  }

  @override
  void dispose() {
    _phones.activity.removeListener(_phonesChanged);
    _phones.removeListener(_phonesChanged);
    _away.dispose();
    if (_edgesTaken == true) unawaited(widget.services.native.pictureTakesEdges(false));
    super.dispose();
  }

  /// The middle of the screen's left and right edges goes to the picture only while a tab's picture
  /// is on screen (docs/123 “边到边”): not on the list, not on another section, not while the app is
  /// away. Everywhere else the system's edge swipe goes back, as on iOS. Asked only on a change.
  void _edges({bool? hidden}) {
    if (hidden != null) _hidden = hidden;
    final take = mounted && widget.shown && _current != null && !_hidden;
    if (take == (_edgesTaken ?? false)) return;
    _edgesTaken = take;
    unawaited(widget.services.native.pictureTakesEdges(take));
  }

  /// Lists each phone's screens each time it comes online or back to its gateway, allowing `desktop`
  /// or `android`; a removed phone's tabs close.
  void _phonesChanged() {
    final paired = _phones.sessions;
    for (final session in paired) {
      if (noScreensBefore(session.link) != null) {
        _listed.remove(session);
        _answered.remove(session);
        continue;
      }
      final reachable = session.link.reachable;
      final ask = switch (_listed[session]) { null => true, final before => reachable && !before };
      _listed[session] = reachable;
      if (ask) unawaited(_list(session));
    }
    final gone = _tabs.where((t) => !paired.contains(t.phone)).toList();
    _listed.removeWhere((s, _) => !paired.contains(s));
    _answered.removeWhere((s, _) => !paired.contains(s));
    if (gone.isNotEmpty && mounted) {
      setState(() {
        _tabs.removeWhere(gone.contains);
        _current = _tabs.isEmpty ? null : (_current ?? 0).clamp(0, _tabs.length - 1);
      });
      _edges();
    } else if (mounted) {
      setState(() {});
    }
  }

  /// Until the answer, and when the answer is no list (an older gateway), the one screen its grants
  /// name ([_assumed]); a list with nothing in it: no screen yet.
  Future<void> _list(PhoneSession session) async {
    final link = session.link;
    try {
      final listed = await link.request('desktop.screens', const {});
      if (listed['screens'] is! List) return;
      final screens = {
        for (final s in (listed['screens']! as List).whereType<Map<Object?, Object?>>())
          if (s['id'] case final String id) id: s['state'] as String?,
      };
      if (!mounted || !_listed.containsKey(session)) return;
      if (screens.isEmpty) {
        setState(() => _answered[session] = NoScreens.notYet);
      } else {
        session.screens.value = screens; // Phones.activity: this list and 设置 again
      }
    } on LinkError catch (e) {
      if (mounted && _listed.containsKey(session) && e.code == 'not_granted') {
        setState(() => _answered[session] = _notGranted(link));
      }
      // Anything else: the Linux desktop alone; opening it says what is wrong.
    } on Object {
      // as above
    }
  }

  /// Opens [screen] of [phone] in a tab, or goes to its tab when it is open already.
  void open(PhoneSession phone, String screen) {
    final at = _tabs.indexWhere((t) => t.same(phone, screen));
    setState(() {
      if (at >= 0) {
        _current = at;
      } else {
        _tabs.add(_Tab(phone, screen));
        _current = _tabs.length - 1;
      }
    });
    _edges();
  }

  void _close(int index) {
    setState(() {
      _tabs.removeAt(index);
      final current = _current;
      if (_tabs.isEmpty) {
        _current = null;
      } else if (current != null && current >= index) {
        _current = (current - 1).clamp(0, _tabs.length - 1);
      }
    });
    _edges();
  }

  /// Back to the list; the tabs stay connected.
  void _toList() {
    setState(() => _current = null);
    _edges();
  }

  String _tabLabel(_Tab tab) => '${_phones.nameOf(tab.phone)} · ${_screenName(tab.screen)}';

  @override
  Widget build(BuildContext context) {
    final current = _current;
    final c = RungicTheme.of(context).colors;
    // Every open screen stays built (its session lives in its state); only the one on view shows
    // a picture.
    final pictures = IndexedStack(
      index: current ?? 0,
      sizing: StackFit.expand,
      children: [
        for (final (i, tab) in _tabs.indexed)
          DesktopPage(
            key: tab.key,
            services: widget.services,
            phone: tab.phone,
            screen: tab.screen,
            shown: widget.shown && i == current,
          ),
      ],
    );
    return PopScope(
      // The system's back goes from a tab to the list (still connected), then as everywhere else.
      canPop: current == null || !widget.shown,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && current != null && widget.shown) _toList();
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_tabs.isNotEmpty)
            Offstage(
              offstage: current == null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _tabBar(),
                  Container(height: RungicTokens.hairline, color: c.line),
                  Expanded(child: pictures),
                ],
              ),
            ),
          if (current == null) ColoredBox(color: c.background, child: _listView(context)),
        ],
      ),
    );
  }

  Widget _tabBar() => SizedBox(
    height: RungicTokens.topBar,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: RungicTokens.inset),
      child: Row(
        children: [
          RIconButton(icon: 'back', label: '回到列表（不断开）', onPressed: _toList),
          const SizedBox(width: RungicTokens.spaceXs),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final (i, tab) in _tabs.indexed) ...[
                    if (i > 0) const SizedBox(width: RungicTokens.spaceS),
                    RDesktopTab(
                      key: ValueKey('tab-${tab.phone.id}-${tab.screen}'),
                      label: _tabLabel(tab),
                      color: phoneColor(context, _phones, tab.phone),
                      online: phoneOnline(tab.phone),
                      current: i == _current,
                      onTap: () => setState(() => _current = i),
                      onClose: () => _close(i),
                    ),
                  ],
                ],
              ),
            ),
          ),
          RIconButton(icon: 'plus', label: '再打开一个', onPressed: _toList),
        ],
      ),
    ),
  );

  /// Every paired phone, allowed or not: with several, each under its mark (RPhoneMark, as a text
  /// or a call shows whose it is); one alone as before there were several.
  Widget _listView(BuildContext context) {
    final several = _phones.sessions.length > 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const RPageHeader(title: '远程桌面'),
        Expanded(
          child: RPageBody(
            children: [
              for (final phone in _phones.sessions) ...[
                if (several)
                  Padding(
                    key: ValueKey('phone-screens-${phone.id}'),
                    padding: const EdgeInsets.fromLTRB(RungicTokens.spaceXs, RungicTokens.spaceXl, RungicTokens.spaceXs, RungicTokens.spaceS),
                    child: phoneMark(context, _phones, phone),
                  )
                else
                  const RSectionLabel('打开哪个屏幕', inset: RungicTokens.spaceXs),
                RListGroup(children: _rows(phone)),
              ],
              const SizedBox(height: RungicTokens.spaceS),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs),
                child: RNote('可以同时开几个；开着的在上面的标签之间切换，关掉标签才断开。'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// [phone]'s screens; when it has none to open, the line saying why, and still its open tabs (a
  /// way back to them, and to their ×).
  List<Widget> _rows(PhoneSession phone) {
    final reason = noScreensBefore(phone.link) ?? _answered[phone];
    bool isOpen(String id) => _tabs.any((tab) => tab.same(phone, id));
    return [
      if (reason != null) _why(phone, reason),
      for (final MapEntry(key: id, value: state) in (phone.screens.value ?? _assumed(phone.link)).entries)
        if (reason == null || isOpen(id))
          RListRow(
            key: ValueKey('screen-${phone.id}-$id'),
            title: _screenName(id),
            subtitle: switch ((id, state)) {
              ('desktop', _) => widget.services.capabilities.touchFirst
                  ? 'Rungic 的 Linux 桌面，用手指操作'
                  : 'Rungic 的 Linux 桌面，用这台电脑的鼠标和键盘操作',
              ('android', 'asleep') => '已休眠，打开后可以唤醒',
              ('android', 'locked') => '已锁定，打开后可以在键盘上输入密码',
              ('android', _) => '手机上的 Android 画面，带返回、主屏幕等按键',
              _ => null,
            },
            leading: RIcon(id == 'android' ? 'phone' : 'monitor', size: RungicTokens.iconL),
            value: isOpen(id) ? '已打开' : null,
            accessory: RAccessory.chevron,
            onTap: () => open(phone, id),
          ),
    ];
  }

  /// The screen listed before `desktop.screens` answers: the Linux desktop, or Android's for a phone
  /// that allowed only `android` (网关模式).
  static Map<String, String?> _assumed(PhoneLink link) =>
      link.grants.contains('desktop') ? const {'desktop': null} : const {'android': null};

  /// The one line of a phone without screens; not a way in. Its words are Link's own elsewhere:
  /// 不在线 and 重试 as OfflineNotice, 手机没有允许…使用 as the menu-bar panel, and the phone's own
  /// page names (设置 › 连接电脑, 允许这台电脑, 远程桌面: agent/assistant/app/qml,
  /// LinkComputerPage.qml; in 网关模式 Rungic 助手's 配对连接, 移除, 允许它用 and Android 画面:
  /// apps/rungic_helper, home.dart and pair_pages.dart). The helper has no switch per device after
  /// pairing, so its way is to pair again.
  Widget _why(PhoneSession phone, NoScreens reason) {
    final link = phone.link;
    final dim = RungicTheme.of(context).colors.dim;
    final here = widget.services.capabilities.here;
    final (icon, title, detail) = switch (reason) {
      NoScreens.offline when link.status == LinkStatus.connecting => ('refresh', '正在连接…', null),
      NoScreens.offline => ('alert', '手机不在线，稍后会自动重连', null),
      NoScreens.notAllowed when link.gatewayLink != null => (
        'key',
        '手机没有允许$here看 Android 画面',
        '在手机上打开 Rungic 助手，在「配对连接」里移除$here，再配对一次；配对时在「允许它用」里打开「Android 画面」',
      ),
      NoScreens.notAllowed => (
        'key',
        '手机没有允许$here使用远程桌面',
        '在手机上打开 Rungic 的 设置 › 连接电脑，点$here，在「允许这台电脑」里打开「远程桌面」',
      ),
      NoScreens.notYet => (
        'eye-off',
        '这台手机还不能远程画面',
        link.gatewayLink != null ? '网关模式下，${gatewayHost(link)} 上的网关还没有手机的画面' : '手机没有列出能打开的屏幕',
      ),
    };
    final offline = reason == NoScreens.offline && link.status == LinkStatus.offline;
    return RListRow(
      key: ValueKey('no-screens-${phone.id}'),
      title: title,
      subtitle: detail,
      titleMaxLines: 2,
      leading: RIcon(icon, size: RungicTokens.iconL, color: dim),
      trailing: offline ? (_) => RPillButton(label: '重试', compact: true, onPressed: link.connectNow) : null,
    );
  }
}
