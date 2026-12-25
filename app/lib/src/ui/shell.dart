import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

import '../app/phones.dart';
import '../protocol/models.dart';
import '../platform/native.dart';
import '../protocol/phone_link.dart';
import '../protocol/wire.dart';
import 'app.dart';
import 'calls_page.dart';
import 'desktop_page.dart';
import 'pair_page.dart';
import 'phone_look.dart';
import 'settings_page.dart';
import 'sms_page.dart';

/// The main window's pages, in the sidebar's order.
enum Section { sms, calls, desktop, settings }

/// Opens the main window at a page, or goes back to the menu-bar panel.
class LinkNav extends InheritedWidget {
  const LinkNav({required this.open, required this.section, this.addPhone, required super.child, super.key});

  final void Function(Section section) open;

  /// 添加手机 (设置 › 手机): the pair page where the pages are. Null where nothing adds.
  final VoidCallback? addPhone;

  /// The page on view in the main window; null while the panel shows.
  final Section? section;

  static LinkNav of(BuildContext context) => maybeOf(context)!;

  /// Null for a page shown on its own (renders, tests).
  static LinkNav? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<LinkNav>();

  @override
  bool updateShouldNotify(LinkNav old) => old.section != section;
}

/// Two faces of the one window (docs/123): the panel under the menu-bar item (pairing, the
/// phone's state, a way into each part) and the main window (短信, 电话, 远程桌面 and 设置). Closing
/// the window hides it; the next click on the menu-bar item shows the panel again. Without a menu
/// bar (LinkCapabilities.menuBar: Android) there is no panel: the app opens at 短信.
///
/// The main window follows its width (RungicWidth), never the platform: expanded, the sidebar
/// beside the page; medium, a rail of the sections; compact, one pane and the sections in a bar at
/// the bottom. A Mac window made narrow looks as a phone does.
///
/// With several phones (docs/123 “几台手机”) every page shows all of them together: there is no
/// phone on view and nothing to switch. The sidebar and the panel list every phone with its state;
/// 设置 › 手机 › 添加手机 puts the pair page where the pages are.
class LinkShell extends StatefulWidget {
  const LinkShell({required this.services, this.initial, super.key});

  final Services services;

  /// Renders and tests: start in the main window at this page.
  final Section? initial;

  @override
  State<LinkShell> createState() => _LinkShellState();
}

class _LinkShellState extends State<LinkShell> {
  Services get s => widget.services;
  bool get _panel => s.capabilities.menuBar;
  late Section? _section = widget.initial ?? (_panel ? null : Section.sms);
  StreamSubscription<void>? _hidden;
  StreamSubscription<NotificationAction>? _calls;

  /// The pair page is out for 添加手机.
  bool _adding = false;

  /// Back in the app: what it shows is brought up to date (Phones.catchUp).
  late final AppLifecycleListener _back;

  /// Whether a phone was paired when last seen (the last one removed: back to pairing).
  late bool _paired = s.phones.paired;

  @override
  void initState() {
    super.initState();
    // Phones hears a text's notification tap before any page does (it listens from the start), so
    // this runs first: the SMS page then takes the conversation.
    s.phones.addListener(_phonesChanged);
    s.phones.activity.addListener(_activity);
    _hidden = s.native.windowHidden.listen((_) => _toPanel());
    // The floating window's call in progress was tapped (Android): back to the call's page.
    _calls = s.native.notificationActions.where((a) => a.action == 'openCall').listen((_) => _callOpening());
    _back = AppLifecycleListener(onResume: () => s.phones.catchUp());
    _publishStatus();
  }

  @override
  void dispose() {
    s.phones.removeListener(_phonesChanged);
    s.phones.activity.removeListener(_activity);
    unawaited(_hidden?.cancel());
    unawaited(_calls?.cancel());
    _back.dispose();
    super.dispose();
  }

  /// A phone added or removed, a pairing started or ended, a text's notification tapped.
  void _phonesChanged() {
    if (!mounted) return;
    if (_paired && !s.phones.paired && _section != null) _toPanel();
    _paired = s.phones.paired;
    setState(() {});
    _publishStatus();
    _smsOpening();
  }

  /// Any phone's link, texts or calls changed.
  void _activity() {
    _publishStatus();
    if (mounted) setState(() {});
  }

  void _addPhone() {
    if (!mounted) return;
    final wasPanel = _section == null;
    setState(() {
      _adding = true;
      _section ??= Section.sms;
    });
    if (wasPanel && _panel) unawaited(s.native.setLargeWindow(true));
  }

  void _addDone() {
    if (mounted && _adding) setState(() => _adding = false);
  }

  /// A tap on a text's notification: to the SMS page, over whatever was open.
  void _smsOpening() {
    if (s.phones.opening == null || !mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    if (_section != Section.sms) _open(Section.sms);
  }

  void _callOpening() {
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    _open(Section.calls);
  }

  void _open(Section section) {
    if (!s.phones.paired) return;
    final wasPanel = _section == null;
    setState(() {
      _section = section;
      _adding = false;
    });
    if (wasPanel && _panel) unawaited(s.native.setLargeWindow(true));
  }

  void _toPanel() {
    if (!_panel || _section == null || !mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    setState(() {
      _section = null;
      _adding = false;
    });
    unawaited(s.native.setLargeWindow(false));
  }

  /// The menu-bar item (Android: the ongoing notification) names every phone and its state; with
  /// one phone, the battery beside the icon while online. Any phone paired, or a pairing under
  /// way, counts as paired, so Android's foreground service keeps the app on the network for every
  /// phone, and while the person reads the digits elsewhere (Phones.pairing).
  void _publishStatus() {
    final phones = s.phones;
    final pairing = phones.sessions.isEmpty && phones.pairing;
    final status = presenceStatus(phones);
    unawaited(s.native.setStatus(
      title: status.title,
      tooltip: pairing ? '正在配对…' : status.tooltip,
      online: phones.anyOnline,
      paired: phones.sessions.isNotEmpty || phones.pairing,
    ));
  }

  @override
  Widget build(BuildContext context) => Builder(
    builder: (context) {
      final unpaired = !s.phones.paired;
      final section = unpaired ? null : _section ?? (_panel ? null : Section.sms);
      // Each face lies in REdgeFrame (edge to edge: the system's bars, cut-outs and the soft
      // keyboard; all zero on a Mac), which paints its own ground: under a remote desktop's picture
      // RungicFrame paints none (RungicFrame.seeThrough).
      return LinkNav(
        open: _open,
        section: _adding ? null : section,
        addPhone: _addPhone,
        child: unpaired
            ? REdgeFrame(body: PairPage(services: s))
            : section == null
            ? REdgeFrame(body: MenuPanel(services: s))
            : MainWindow(services: s, section: section, adding: _adding ? PairPage(services: s, adding: true, onDone: _addDone) : null),
      );
    },
  );
}

/// What the menu-bar item (Android: the ongoing notification's title and text) says: one phone,
/// its battery and `name · state`; several, every phone by name with its state in a few words.
({String title, String tooltip}) presenceStatus(Phones phones) {
  final sessions = phones.sessions;
  if (sessions.length == 1) {
    final link = sessions.single.link;
    final battery = link.device?.battery;
    return (
      title: link.status == LinkStatus.online && battery != null ? '$battery%' : '',
      tooltip: '${phones.nameOf(sessions.single)} · ${statusLine(link)}',
    );
  }
  final online = sessions.where((p) => p.link.status == LinkStatus.online).length;
  return (
    title: sessions.isEmpty ? '' : '$online/${sessions.length} 台在线',
    tooltip: [for (final p in sessions) '${phones.nameOf(p)} · ${phoneShortLine(phones, p)}'].join('；'),
  );
}

/// The host a 网关模式 gateway runs on: its address as the person typed it (docs/123 §2), not shortened.
String gatewayHost(PhoneLink link) => link.endpoint?.host ?? link.phone?.addresses.firstOrNull?.host ?? '';

/// The phone's state in one line: how it is reached, the battery, the network. In 网关模式
/// (docs/123 §10) the gateway's host instead of the route, and when the phone is not connected to it, that.
String statusLine(PhoneLink link) {
  final device = link.device;
  final gateway = link.gatewayLink;
  return switch (link.status) {
    LinkStatus.online when gateway != null && !gateway.up =>
      '经 ${gatewayHost(link)} · ${phoneName(link.phone?.name)} 没连上 ${gatewayHost(link)}',
    LinkStatus.online => [
      gateway != null ? '经 ${gatewayHost(link)}' : routeLabel(link.endpoint?.route),
      if (device?.battery case final b?) '电量 $b%${device?.charging == true ? '，正在充电' : ''}',
      if (device?.network case final n?) switch (n) { 'wifi' => 'Wi-Fi', 'cellular' => '移动网络', _ => '手机没有网络' },
    ].where((part) => part.isNotEmpty).join(' · '),
    LinkStatus.connecting => '正在连接…',
    LinkStatus.offline => '不在线',
    LinkStatus.unpaired => '未配对',
  };
}

/// The phone is not reachable: say so, with 重试 (the link retries by itself too). [name]: the
/// phone's, with several. In 网关模式 the gateway may be reachable while the phone is not
/// connected to it: what stops, and how it comes back.
class OfflineNotice extends StatelessWidget {
  const OfflineNotice({required this.link, required this.here, this.name, super.key});

  final PhoneLink link;

  /// This device in a sentence (LinkCapabilities.here): 这台电脑, 这台设备.
  final String here;
  final String? name;

  /// The words while [link] is offline: the phone removed [here]'s pairing (its gateway refuses this
  /// computer: `not_paired`, or the connection closed before `hello`, §3), or why it is not
  /// reachable when the link knows, or only that it is not.
  static String offline(PhoneLink link, {required String here, String? name}) {
    final who = name == null ? '手机' : '$name ';
    return switch (link.lastError) {
      null => '$who不在线，稍后会自动重连。',
      LinkError(code: 'not_paired') => '$who已经移除了$here的配对，请重新配对：在设置里移除这台手机，再添加手机。',
      final error => '$who不在线：${error.message.isEmpty ? error : error.message}',
    };
  }

  /// The words of the notice while a 网关模式 gateway has no phone (null otherwise); [name] as above.
  static String? gatewayDown(PhoneLink link, {DateTime? now, String? name}) {
    final gateway = link.gatewayLink;
    if (link.status != LinkStatus.online || gateway == null || gateway.up) return null;
    final phone = name ?? phoneName(link.phone?.name);
    final host = gatewayHost(link);
    final minutes = gateway.since == null ? null : (now ?? DateTime.now()).difference(gateway.since!).inMinutes;
    final when = minutes == null || minutes < 1 ? '断开了' : '断开 $minutes 分钟了';
    return '$phone 和 $host $when：短信、电话、通话声音都停着，来电这台电脑也收不到。'
        '$phone 连回能到 $host 的 Wi-Fi，或者插回 $host，就会自己恢复。';
  }

  @override
  Widget build(BuildContext context) {
    if (gatewayDown(link, name: name) case final words?) {
      return Padding(
        padding: const EdgeInsets.only(bottom: RungicTokens.spaceM),
        child: RNotice(words, tone: RTone.attention),
      );
    }
    if (link.status != LinkStatus.offline) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: RungicTokens.spaceM),
      child: RNotice(
        offline(link, here: here, name: name),
        tone: RTone.attention,
        action: RPillButton(label: '重试', compact: true, onPressed: link.connectNow),
      ),
    );
  }
}

/// The call going on, as CallBar: opens 电话; answer while it rings; hang up. A phone's ringing
/// call first, else the first call going on (Phones.callSession); with several phones it names
/// its phone, and answering goes to that phone.
class LiveCallBar extends StatelessWidget {
  const LiveCallBar({required this.services, required this.onOpen, super.key});

  final Services services;
  final VoidCallback onOpen;

  /// Whether any phone has a call going on.
  static bool shows(Services services) => services.phones.callSession != null;

  @override
  Widget build(BuildContext context) {
    final session = services.phones.callSession;
    final calls = session?.calls;
    final call = calls?.live.where((c) => c.state == CallState.ringing).firstOrNull ?? calls?.live.firstOrNull;
    if (session == null || calls == null || call == null) return const SizedBox.shrink();
    final ringing = call.state == CallState.ringing;
    final several = services.phones.sessions.length > 1;
    return RCallBar(
      mode: callMode(call, waiting: calls.waitingForAudio(call.id)),
      label: callNumber(call),
      detail: several ? '${callStateLabel(call.state)} · ${services.phones.nameOf(session)}' : callStateLabel(call.state),
      onOpen: onOpen,
      onAnswer: ringing ? () => unawaited(calls.answer(call)) : null,
      onHangUp: () => unawaited(calls.hangUp(call)),
    );
  }
}

/// Every phone, one under another: its dot, its name and its state in a few words (the sidebar
/// and the panel). Nothing to switch: the pages show them all.
class PhoneList extends StatelessWidget {
  const PhoneList({required this.services, super.key});

  final Services services;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final phones = services.phones;
    if (phones.sessions case [final only]) return _one(context, only);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final session in phones.sessions)
          Padding(
            key: ValueKey('side-phone-${session.id}'),
            padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceM, vertical: RungicTokens.spaceXs + RungicTokens.spaceXxs),
            child: Semantics(
              label: '${phones.nameOf(session)}，${phoneShortLine(phones, session)}',
              child: ExcludeSemantics(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: RPhoneDot.bodyInset),
                      child: phoneDot(context, phones, session),
                    ),
                    const SizedBox(width: RungicTokens.spaceM),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(phones.nameOf(session), maxLines: 1, overflow: TextOverflow.ellipsis,
                               style: t.text(RungicTokens.body, weight: RungicTokens.weightMedium,
                                             color: phoneOnline(session) ? t.colors.text : t.colors.dim)),
                          Text(phoneShortLine(phones, session), maxLines: 1, overflow: TextOverflow.ellipsis,
                               style: t.text(RungicTokens.label, color: t.colors.dim)),
                        ],
                      ),
                    ),
                    if (session.link.status == LinkStatus.offline)
                      RInlineButton(label: '重试', onPressed: session.link.connectNow),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// One phone: as before there were several (its name large, a dot and how it is reached).
  Widget _one(BuildContext context, PhoneSession session) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final link = session.link;
    return Row(
      key: ValueKey('side-phone-${session.id}'),
      children: [
        Container(
          width: RungicTokens.touch,
          height: RungicTokens.touch,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: c.fill, shape: BoxShape.circle),
          child: const RIcon('phone', size: RungicTokens.iconL),
        ),
        const SizedBox(width: RungicTokens.spaceM),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(services.phones.nameOf(session), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.text(RungicTokens.title)),
              Row(
                children: [
                  Container(
                    width: RungicTokens.dot,
                    height: RungicTokens.dot,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: link.status == LinkStatus.online ? c.positive : c.faint),
                  ),
                  const SizedBox(width: RungicTokens.spaceS - RungicTokens.spaceXxs),
                  Expanded(
                    child: Text(statusLine(link), maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: t.text(RungicTokens.label, color: c.dim)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// What a page can do with every phone's grants: a section opens while some phone online allows
/// one of its grants (远程桌面: [screenGrants], or [opensDesktop]); the count is every phone's unread
/// texts.
extension Workspace on Services {
  bool allows(List<String> grants) => phones.sessions.any((s) => grants.any(s.link.grants.contains));

  bool usable(List<String> grants) =>
      phones.sessions.any((s) => s.link.status == LinkStatus.online && grants.any(s.link.grants.contains));

  /// 远程桌面 opens while a phone allows one of [screenGrants], and for a phone in 网关模式 that
  /// allows neither: its page says how to allow 「Android 画面」 (Rungic 助手 has no switch after
  /// pairing, docs/123 §5.4). Elsewhere a phone without the grant keeps 远程桌面 shut, as before.
  /// [online]: counting only phones online (the menu-bar panel, as [usable]).
  bool opensDesktop({bool online = false}) => phones.sessions.any((s) =>
      (!online || s.link.status == LinkStatus.online) &&
      (screenGrants.any(s.link.grants.contains) || s.link.gatewayLink != null));

  int get unread => phones.sessions.fold(0, (sum, s) => sum + (s.link.grants.contains('sms') ? s.sms.unread : 0));
}

/// The menu-bar panel: every phone, a call going on, then 短信, 电话 and 远程桌面 over all of
/// them, each opening the main window at its page.
class MenuPanel extends StatelessWidget {
  const MenuPanel({required this.services, super.key});

  final Services services;

  @override
  Widget build(BuildContext context) {
    final nav = LinkNav.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([services.phones, services.phones.activity]),
      builder: (context, _) {
        final phones = services.phones;
        final latest = [
          for (final s in phones.sessions)
            if (s.sms.threads.firstOrNull case final t?) (s, t),
        ]..sort((a, b) => b.$2.last.date.compareTo(a.$2.last.date));
        String? notAllowed(List<String> grants) => services.allows(grants) ? null : '手机没有允许这台电脑使用';
        final unread = services.unread;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(RungicTokens.groupMargin, RungicTokens.spaceL, RungicTokens.groupMargin, RungicTokens.spaceL),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: RungicTokens.spaceM),
                child: PhoneList(services: services),
              ),
              // One phone: offline says so here, with 重试 (several: each row has its own 重试).
              if (phones.sessions case [final only]) OfflineNotice(link: only.link, here: services.capabilities.here),
              if (LiveCallBar.shows(services))
                Padding(
                  padding: const EdgeInsets.only(bottom: RungicTokens.spaceM),
                  child: LiveCallBar(services: services, onOpen: () => nav.open(Section.calls)),
                ),
              RListGroup(children: [
                RListRow(
                  title: '短信',
                  leading: const RIcon('message', size: RungicTokens.iconL),
                  subtitle: notAllowed(const ['sms']) ?? switch (latest.firstOrNull) {
                    null => '没有短信',
                    (final s, final t) => [
                      s.sms.sender(t.address).line,
                      if (phones.sessions.length > 1) phones.nameOf(s),
                    ].join(' · '),
                  },
                  subtitleMaxLines: 1,
                  value: unread > 0 ? '$unread 条未读' : null,
                  accessory: RAccessory.chevron,
                  enabled: services.usable(const ['sms']) || (services.allows(const ['sms']) && latest.isNotEmpty),
                  onTap: () => nav.open(Section.sms),
                ),
                RListRow(
                  title: '电话',
                  leading: const RIcon('phone', size: RungicTokens.iconL),
                  subtitle: notAllowed(const ['calls']) ?? '拨号和最近通话',
                  accessory: RAccessory.chevron,
                  enabled: services.usable(const ['calls']),
                  onTap: () => nav.open(Section.calls),
                ),
                RListRow(
                  title: '远程桌面',
                  leading: const RIcon('monitor', size: RungicTokens.iconL),
                  subtitle: notAllowed(screenGrants) ?? '在这台电脑上操作手机的桌面',
                  accessory: RAccessory.chevron,
                  enabled: services.opensDesktop(online: true),
                  onTap: () => nav.open(Section.desktop),
                ),
              ]),
              const SizedBox(height: RungicTokens.spaceXl),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  RPillButton(label: '设置', icon: 'settings', onPressed: () => nav.open(Section.settings)),
                  RPillButton(label: '打开主窗口', onPressed: () => nav.open(Section.sms)),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The main window at its width (RungicWidth): expanded, the sidebar (the phone, a call going on,
/// the pages, 设置 at the bottom) and the page beside it; medium, a rail of the sections; compact,
/// the page alone with the sections in a bar at the bottom (hidden while the keyboard is up). The
/// pages are the same widgets at every width and keep their state when the window is resized.
class MainWindow extends StatefulWidget {
  const MainWindow({required this.services, required this.section, this.adding, super.key});

  final Services services;
  final Section section;

  /// 添加手机: the pair page in the pages' place, no section current.
  final Widget? adding;

  @override
  State<MainWindow> createState() => _MainWindowState();
}

class _MainWindowState extends State<MainWindow> {
  final _pages = GlobalKey(debugLabel: 'pages');

  @override
  Widget build(BuildContext context) {
    final services = widget.services;
    final section = widget.adding == null ? widget.section : null;
    final width = RungicWidth.of(context);
    final pages = widget.adding ?? IndexedStack(
      key: _pages,
      index: widget.section.index,
      children: [
        SmsPage(services: services),
        CallsPage(services: services),
        DesktopSection(services: services, shown: section == Section.desktop),
        SettingsPage(services: services),
      ],
    );
    if (width == RungicWidth.expanded) {
      return REdgeFrame(
        side: SizedBox(width: RungicTokens.sidebarWidth, child: Sidebar(services: services, section: section)),
        body: pages,
      );
    }
    final nav = LinkNav.of(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    // The page, with what the sidebar would say above and below it: the phone offline (one phone;
    // with several, an offline phone says so where it shows: its hollow mark, its conversation,
    // its screens, 设置), the call.
    final body = ListenableBuilder(
      listenable: Listenable.merge([services.phones, services.phones.activity]),
      builder: (context, child) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (services.phones.sessions case [final only] when only.link.status == LinkStatus.offline && section != Section.desktop)
            Padding(
              padding: const EdgeInsets.fromLTRB(RungicTokens.groupMargin, RungicTokens.spaceS, RungicTokens.groupMargin, 0),
              child: OfflineNotice(link: only.link, here: services.capabilities.here),
            ),
          Expanded(child: child!),
          if (LiveCallBar.shows(services) && section != Section.calls && !keyboard)
            Padding(
              padding: const EdgeInsets.fromLTRB(RungicTokens.groupMargin, RungicTokens.spaceS, RungicTokens.groupMargin, RungicTokens.spaceS),
              child: LiveCallBar(services: services, onOpen: () => nav.open(Section.calls)),
            ),
        ],
      ),
      child: pages,
    );
    // The rail or the bar at the bottom on the side panel's ground, out to the screen's edges.
    if (width == RungicWidth.medium) {
      return REdgeFrame(
        side: SizedBox(
          width: RungicTokens.railWidth,
          child: SectionTabs(services: services, section: section, axis: Axis.vertical),
        ),
        body: body,
      );
    }
    return REdgeFrame(
      body: body,
      bottom: keyboard ? null : SectionTabs(services: services, section: section, axis: Axis.horizontal),
    );
  }
}

/// The sections as RSectionTabs: a rail (medium) or the bar at the bottom (compact). Gated by the
/// phone's grants as the sidebar is; 短信 counts the unread.
class SectionTabs extends StatelessWidget {
  const SectionTabs({required this.services, required this.section, required this.axis, super.key});

  final Services services;

  /// Null while 添加手机 is out.
  final Section? section;
  final Axis axis;

  @override
  Widget build(BuildContext context) {
    final nav = LinkNav.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([services.phones, services.phones.activity]),
      builder: (context, _) {
        Widget tab(Section s, String label, String icon, {bool enabled = true, int? count}) => RSectionTab(
          key: ValueKey('tab-${s.name}'),
          label: label,
          icon: icon,
          current: section == s,
          count: count,
          enabled: enabled,
          onTap: () => nav.open(s),
        );
        final tabs = [
          tab(Section.sms, '短信', 'message', enabled: services.allows(const ['sms']), count: services.unread),
          tab(Section.calls, '电话', 'phone', enabled: services.allows(const ['calls'])),
          tab(Section.desktop, '远程桌面', 'monitor', enabled: services.opensDesktop()),
          tab(Section.settings, '设置', 'settings'),
        ];
        if (axis == Axis.horizontal) {
          return Row(children: [for (final t in tabs) Expanded(child: t)]);
        }
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs, vertical: RungicTokens.spaceL),
          child: Column(
            children: [
              for (final t in tabs.take(3)) ...[t, const SizedBox(height: RungicTokens.spaceS)],
              const Spacer(),
              tabs.last,
            ],
          ),
        );
      },
    );
  }
}

class Sidebar extends StatelessWidget {
  const Sidebar({required this.services, required this.section, super.key});

  final Services services;

  /// Null while 添加手机 is out.
  final Section? section;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    final nav = LinkNav.of(context);
    return ColoredBox(
      color: c.side,
      child: ListenableBuilder(
        listenable: Listenable.merge([services.phones, services.phones.activity]),
        builder: (context, _) {
          RNavItem item(Section s, String label, String icon, {bool enabled = true, int? count}) => RNavItem(
            label: label,
            icon: icon,
            current: section == s,
            count: count,
            enabled: enabled,
            onTap: () => nav.open(s),
          );
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceS, vertical: RungicTokens.spaceL),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PhoneList(services: services),
                const SizedBox(height: RungicTokens.spaceM),
                if (LiveCallBar.shows(services))
                  Padding(
                    padding: const EdgeInsets.only(bottom: RungicTokens.spaceM),
                    child: LiveCallBar(services: services, onOpen: () => nav.open(Section.calls)),
                  ),
                item(Section.sms, '短信', 'message', enabled: services.allows(const ['sms']), count: services.unread),
                const SizedBox(height: RungicTokens.spaceXxs),
                item(Section.calls, '电话', 'phone', enabled: services.allows(const ['calls'])),
                const SizedBox(height: RungicTokens.spaceXxs),
                item(Section.desktop, '远程桌面', 'monitor', enabled: services.opensDesktop()),
                const Spacer(),
                item(Section.settings, '设置', 'settings'),
              ],
            ),
          );
        },
      ),
    );
  }
}
