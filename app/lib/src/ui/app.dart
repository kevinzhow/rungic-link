import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:rungic_ui/rungic_ui.dart';

import '../app/background_care.dart';
import '../app/call_center.dart';
import '../app/phones.dart';
import '../app/sms_center.dart';
import '../platform/capabilities.dart';
import '../platform/discovery.dart';
import '../platform/native.dart';
import '../protocol/connection.dart';
import '../protocol/identity.dart';
import '../protocol/phone_link.dart';
import 'shell.dart';

export '../app/phones.dart' show phoneName;

/// What every page uses. [phones]: every paired phone; the pages show them together (there is no
/// phone on view). Tests and renders give one phone's link, SMS and call centres instead.
class Services {
  Services({
    required this.identity,
    PhoneLink? link,
    required this.native,
    required this.discovery,
    SmsCenter? sms,
    CallCenter? calls,
    Phones? phones,
    this.capabilities = LinkCapabilities.macos,
    this.background,
  }) : phones = phones ?? Phones.fixed([PhoneSession(link: link!, sms: sms!, calls: calls!)]);

  final LinkIdentity identity;
  final NativeBridge native;
  final LanDiscovery discovery;

  /// Every paired phone.
  final Phones phones;

  /// What the native half offers (menu bar, file drop, …); never the layout.
  final LinkCapabilities capabilities;

  /// Staying connected in the background (LinkCapabilities.backgroundCare); null elsewhere.
  final BackgroundCare? background;
}

/// Rungic Link in Rungic's design system (desktop/design/qml/Theme.qml, docs/87): the system's
/// light or dark look, Charcoal's app shell carrying the same tokens for the few Charcoal widgets
/// left (text editing, tooltips).
class RungicLinkApp extends StatelessWidget {
  const RungicLinkApp({this.services, this.home, super.key}) : assert(services != null || home != null);

  final Services? services;

  /// Another first screen (a bubble's, BubbleApp; renders and tests).
  final Widget? home;

  @override
  Widget build(BuildContext context) => CharcoalApp(
    title: 'Rungic Link',
    lightPack: rungicCharcoalPack(RungicTokens.lightTokens),
    darkPack: rungicCharcoalPack(RungicTokens.darkTokens),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
    locale: const Locale('zh', 'CN'),
    builder: (context, child) => RungicFrame(child: child ?? const SizedBox.shrink()),
    home: home ?? LinkShell(services: services!),
  );
}

/// The Rungic tokens of the system's look, the page ground and the default text under [child].
class RungicFrame extends StatelessWidget {
  const RungicFrame({required this.child, super.key});

  final Widget child;

  /// How many pages show a remote desktop whose picture lies below Flutter's
  /// (LinkCapabilities.videoBelow). While any does, the frame paints no ground: the page clears a
  /// hole in its own layer, and a ground under that layer would fill the hole again. Such a page
  /// and the shell paint their own ground instead.
  static final seeThrough = ValueNotifier<int>(0);

  @override
  Widget build(BuildContext context) {
    final dark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final tokens = dark ? RungicTokens.darkTokens : RungicTokens.lightTokens;
    return RungicTheme(
      tokens: tokens,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: systemBarsStyle(tokens),
        child: ValueListenableBuilder<int>(
        valueListenable: seeThrough,
        builder: (context, holes, child) => ColoredBox(
          color: holes > 0 ? tokens.colors.background.withValues(alpha: 0) : tokens.colors.background,
          child: child,
        ),
        child: DefaultTextStyle(
          style: tokens.text(RungicTokens.body),
          child: Material(type: MaterialType.transparency, child: child),
        ),
      ),
      ),
    );
  }

  /// The system's bars over every page (docs/123 “边到边”): see-through, so the grounds REdgeFrame
  /// paints under them show (no scrim on Android's three-button bar either: every page has a
  /// token ground there, never content scrolling under it), with icons dark on the light look and
  /// light on the dark one. iOS reads only statusBarBrightness; a Mac has no such bars.
  static SystemUiOverlayStyle systemBarsStyle(RungicTokens tokens) {
    final dark = tokens.dark;
    final clear = rungicClear(tokens.colors.background);
    final icons = dark ? Brightness.light : Brightness.dark;
    return SystemUiOverlayStyle(
      statusBarColor: clear,
      statusBarIconBrightness: icons,
      statusBarBrightness: dark ? Brightness.dark : Brightness.light,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarColor: clear,
      systemNavigationBarDividerColor: clear,
      systemNavigationBarIconBrightness: icons,
      systemNavigationBarContrastEnforced: false,
    );
  }

  /// Lets the window draw under the system's bars (docs/123 “边到边”), the same ask on every
  /// platform: iOS and Android 15+ draw there anyway, Android 10–14 only once asked, and a Mac has
  /// no bars (the platform channel drops the call there). Android takes the ask only from a shown
  /// activity, which comes after main (the engine starts with the process, LinkApplication), so it
  /// is asked again each time the app is resumed, for as long as the returned listener lives.
  static AppLifecycleListener drawUnderSystemBars() {
    void ask() => SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    ask();
    return AppLifecycleListener(onResume: ask);
  }
}

/// How the computer reached the phone, in plain words.
String routeLabel(LinkRoute? route) => switch (route) {
  LinkRoute.lan => '局域网',
  LinkRoute.mesh => 'VPN 组网',
  LinkRoute.manual => '填写的地址',
  null => '',
};
