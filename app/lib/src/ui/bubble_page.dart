// SPDX-License-Identifier: MIT
/// What an Android bubble shows (docs/123 “Android：对话泡泡”): one conversation of the SMS page with
/// its composer, nothing else of Link. The native half (android/…/Bubbles.kt) says which one
/// (`show`), and shows another in the same engine later.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

import '../app/bubble_relay.dart';
import '../app/phones.dart';
import '../app/sms_text.dart';
import '../platform/capabilities.dart';
import '../platform/discovery.dart';
import '../protocol/identity.dart';
import '../protocol/phone_link.dart';
import '../protocol/wire.dart';
import 'app.dart';
import 'sms_page.dart';

/// The ground (ARGB) of the round pictures of [session]'s conversations: its phone's colour with
/// several phones, else Link's strong fill. The light look's in both looks: white stands on them.
int bubbleGround(Phones phones, PhoneSession session) =>
    (phones.sessions.length > 1 ? rungicLight.phone(phones.colorOf(session)) : rungicLight.strong).toARGB32();

class BubbleApp extends StatefulWidget {
  const BubbleApp({this.clock = DateTime.now, super.key});

  /// Now (tests pin it).
  final DateTime Function() clock;

  @override
  State<BubbleApp> createState() => _BubbleAppState();
}

class _BubbleAppState extends State<BubbleApp> {
  /// The conversation on view: its phone's id and its address.
  (String, String)? _shown;
  RelayedPhones? _relayed;
  Services? _services;

  @override
  void initState() {
    super.initState();
    bubbleChannel.setMethodCallHandler((call) async {
      if (!mounted) return;
      switch (call.method) {
        case 'show':
          _show(call.arguments as Map<Object?, Object?>?);
        case 'state':
          if (call.arguments case final String state when _shown != null) setState(() => _tell(state));
        case 'event':
          final event = call.arguments as Map<Object?, Object?>;
          _relayed?.deliver(event['phone']! as String, event['event']! as String);
      }
    });
    unawaited(bubbleChannel.invokeMethod<Map<Object?, Object?>>('ready').then((show) {
      if (mounted) _show(show);
    }));
  }

  /// Null: the bubble is gone; nothing of it is kept.
  void _show(Map<Object?, Object?>? show) => setState(() {
    _drop();
    _shown = show == null ? null : (show['phone']! as String, show['address']! as String);
    // Null while the app itself is still starting (the bubble brought its process back): `state` follows.
    if (show?['state'] case final String state) _tell(state);
  });

  void _tell(String state) {
    if (_relayed?.update(state) ?? false) return;
    _drop();
    final relayed = _relayed = RelayedPhones(state);
    _services = Services(
      identity: const LinkIdentity(certificatePem: '', privateKeyPem: ''),
      native: relayed.native,
      discovery: LanDiscovery(),
      phones: relayed.phones,
      capabilities: LinkCapabilities.android,
    );
  }

  void _drop() {
    final old = _relayed;
    _relayed = null;
    _services = null;
    // After the pages on it are gone.
    if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
  }

  @override
  void dispose() {
    _relayed?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final services = _services;
    final session = services?.phones.byId(_shown?.$1);
    return RungicLinkApp(home: REdgeFrame(
      body: switch (_shown) {
        null => const SizedBox.shrink(),
        (_, final address) when services != null && session != null =>
          // New with its phones too: without a window no frame is drawn between two bubbles.
          BubbleConversation(key: ValueKey((_shown, services)), services: services, session: session, address: address, clock: widget.clock),
        _ when services != null => const REmptyState(icon: 'message', message: '这台手机已经移除'),
        _ => const REmptyState(busy: true, message: '正在读取…'),
      },
    ));
  }
}

/// The SMS page's conversation alone. While it is on view its texts are read as they come, on the
/// phone and in its notification.
class BubbleConversation extends StatefulWidget {
  const BubbleConversation({required this.services, required this.session, required this.address, this.clock = DateTime.now, super.key});

  final Services services;
  final PhoneSession session;
  final String address;
  final DateTime Function() clock;

  @override
  State<BubbleConversation> createState() => _BubbleConversationState();
}

class _BubbleConversationState extends State<BubbleConversation> {
  late final StreamSubscription<Event> _events;
  late final AppLifecycleListener _lifecycle;
  bool _onView = true;

  /// The last text the notification was told is read.
  Object? _told;

  @override
  void initState() {
    super.initState();
    _events = widget.session.link.events.where((e) => e.name == 'sms.received').listen((event) {
      final address = (event.body['message'] as Map?)?['address'];
      if (_onView && address is String && sameNumber(address, widget.address)) unawaited(widget.session.sms.open(widget.address));
    });
    _lifecycle = AppLifecycleListener(
      onHide: () => _onView = false,
      onShow: () {
        if (_onView) return;
        _onView = true;
        _connect();
        unawaited(widget.session.sms.open(widget.address));
      },
    );
    widget.session.sms.addListener(_read);
    _connect();
  }

  /// Opening a bubble tries the phone at once, as opening Link does (Phones).
  void _connect() {
    if (widget.session.link.status != LinkStatus.online) widget.session.link.connectNow();
  }

  void _read() {
    final last = widget.session.sms.conversations[widget.address]?.where((m) => m.incoming).lastOrNull;
    if (last == null || last.id == _told || !_onView) return;
    _told = last.id;
    unawaited(bubbleChannel.invokeMethod<void>('read'));
  }

  @override
  void dispose() {
    widget.session.sms.removeListener(_read);
    unawaited(_events.cancel());
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      SmsPage(services: widget.services, initialAddress: widget.address, initialPhone: widget.session, alone: true, clock: widget.clock);
}
