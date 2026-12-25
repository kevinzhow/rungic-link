import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

import '../app/phones.dart';
import '../platform/native.dart';
import '../protocol/connection.dart';
import '../protocol/phone_link.dart';
import '../protocol/store.dart';
import 'app.dart';
import 'mic_test_page.dart';
import 'phone_look.dart';
import 'shell.dart';

/// 设置: 手机, every paired phone (its dot, name and state; a tap opens its own page) and 添加手机
/// under them; 后台运行 (Android: battery optimisation, the maker's autostart switch and the texts'
/// bubbles, BackgroundCare); 高级 (folded: this device's id); 调试 (folded: 麦克风测试 and the test phrase).
///
/// A phone's page: its state, how it is reached (连接方式), what it allows, its colour, removing it
/// (only it: the other phones stay connected), and folded under 高级 the port, its id and changing
/// its address.
class SettingsPage extends StatefulWidget {
  const SettingsPage({required this.services, this.advancedOpen = false, this.debugOpen = false, this.initialPhone, super.key});

  final Services services;

  /// Renders and tests: start with 高级 or 调试 unfolded.
  final bool advancedOpen;
  final bool debugOpen;

  /// Renders and tests: start on this phone's page.
  final PhoneSession? initialPhone;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _address = TextEditingController();
  late bool _advanced = widget.advancedOpen;
  late bool _debug = widget.debugOpen;
  bool _micTest = false;
  bool _confirmRemove = false;

  /// The phone whose page is open.
  late PhoneSession? _phone = widget.initialPhone;
  bool _phoneAdvanced = false;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  /// The person chose another address (§2): from now on the phone is reached there and only there.
  Future<void> _change(PhoneLink link) async {
    final address = typedAddress(_address.text);
    if (address == null) return;
    await link.setAddress(address);
    _address.clear();
    if (mounted) setState(() {});
  }

  Future<void> _forget(PhoneSession phone) async {
    setState(() {
      _confirmRemove = false;
      _phone = null;
    });
    await widget.services.phones.forget(phone);
  }

  void _openPhone(PhoneSession? phone) => setState(() {
    _phone = phone;
    _confirmRemove = false;
    _phoneAdvanced = false;
    _address.clear();
  });

  /// 连接方式: the route and the address, e.g. 局域网 · 192.168.1.207 (where the phone is now when
  /// reached over the LAN), 填写的地址 · 198.51.100.26.
  static String _route(PhoneLink link) {
    final address = link.phone?.addresses.firstOrNull;
    if (address == null) return '未设置';
    final endpoint = link.endpoint;
    final shown = address.route == LinkRoute.lan && endpoint != null && endpoint.route == LinkRoute.lan
        ? endpoint.host
        : address.shown;
    return '${routeLabel(address.route)} · $shown';
  }

  static const _grantNames = {'sms': '短信', 'calls': '电话', 'desktop': '远程桌面'};

  /// The `android` grant as the phone's own pairing page names it: 「Android 画面」 where its
  /// gateway lists that screen in `desktop.screens` ([PhoneSession.screens]: Rungic 助手 in 网关模式,
  /// a G100), else Rungic 助手's 取放文件 (a gateway in the phone itself: files and waking the screen,
  /// no screen to watch). Not listed yet: 取放文件, the one that promises nothing.
  static String _grantName(PhoneSession session, String grant) => switch (grant) {
    'android' => (session.screens.value?.containsKey('android') ?? false) ? 'Android 画面' : '取放文件',
    _ => _grantNames[grant] ?? grant,
  };

  @override
  Widget build(BuildContext context) {
    if (_micTest) return MicTestPage(services: widget.services, onBack: () => setState(() => _micTest = false));
    final s = widget.services;
    return ListenableBuilder(
      listenable: Listenable.merge([s.phones, s.phones.activity, s.native.callAudio.debug, ?s.background]),
      builder: (context, _) {
        final phone = _phone;
        if (phone != null && s.phones.sessions.contains(phone)) return _phonePage(phone);
        final debug = s.native.callAudio.debug;
        final add = LinkNav.maybeOf(context)?.addPhone;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const RPageHeader(title: '设置'),
            Expanded(
              child: RPageBody(
                children: [
                  // One phone: its rows here, as before there were several. Several: a row each,
                  // opening that phone's page.
                  if (s.phones.sessions case [final only]) ...[
                    const RSectionLabel('手机', inset: RungicTokens.spaceXs),
                    RListGroup(children: [
                      RListRow(
                        key: ValueKey('phone-${only.id}'),
                        title: s.phones.nameOf(only),
                        subtitle: statusLine(only.link),
                        dot: only.link.status == LinkStatus.online ? RDot.positive : RDot.none,
                      ),
                      ..._phoneRows(only),
                      ?_addRow(add),
                    ]),
                    const SizedBox(height: RungicTokens.spaceS),
                    _removeRow(only),
                  ] else if (s.phones.sessions.isNotEmpty) ...[
                    const RSectionLabel('手机', inset: RungicTokens.spaceXs),
                    RListGroup(children: [
                      for (final session in s.phones.sessions)
                        RListRow(
                          key: ValueKey('phone-${session.id}'),
                          title: s.phones.nameOf(session),
                          subtitle: statusLine(session.link),
                          leading: phoneDot(context, s.phones, session),
                          accessory: RAccessory.chevron,
                          onTap: () => _openPhone(session),
                        ),
                      ?_addRow(add),
                    ]),
                  ],
                  ..._backgroundSection(),
                  const SizedBox(height: RungicTokens.spaceS),
                  if (s.phones.sessions case [final only] when only.link.phone != null) ...[
                    _fold('高级', '连接方式和${s.capabilities.here}的编号', _advanced, () => setState(() => _advanced = !_advanced)),
                    if (_advanced) ...[..._phoneAdvancedSection(only.link, only.link.phone!), ..._advancedSection()],
                  ] else ...[
                    _fold('高级', '${s.capabilities.here}的编号', _advanced, () => setState(() => _advanced = !_advanced)),
                    if (_advanced) ..._advancedSection(),
                  ],
                  const SizedBox(height: RungicTokens.spaceM),
                  _fold('调试', '麦克风测试和测试语音', _debug, () => setState(() => _debug = !_debug)),
                  if (_debug) ...[
                    const SizedBox(height: RungicTokens.spaceS),
                    RListGroup(children: [
                      RListRow(
                        title: '麦克风测试',
                        subtitle: '权限、输入设备、电平、录音回放',
                        accessory: RAccessory.chevron,
                        onTap: () => setState(() => _micTest = true),
                      ),
                      RToggleRow(
                        title: '用测试语音代替麦克风',
                        subtitle: '循环发“测试，一，二，三，四，五。”，通话里也生效；用完记得关掉',
                        value: debug.loop,
                        onChanged: (on) => unawaited(debug.setLoop(on)),
                      ),
                      RListRow(
                        title: debug.speaking ? '正在发测试语音…' : '发一次测试语音',
                        subtitle: '通话里，或麦克风测试开着时，对方会听到它一次',
                        onTap: debug.speaking ? null : () => unawaited(debug.playOnce()),
                        enabled: !debug.speaking,
                      ),
                    ]),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// One phone's page (设置 › 手机 › the phone).
  Widget _phonePage(PhoneSession session) {
    final s = widget.services;
    final phones = s.phones;
    final link = session.link;
    final record = link.phone;
    final several = phones.sessions.length > 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RPageHeader(
          title: phones.nameOf(session),
          leading: RIconButton(icon: 'back', label: '返回设置', onPressed: () => _openPhone(null)),
        ),
        Expanded(
          child: RPageBody(
            children: [
              const SizedBox(height: RungicTokens.spaceS),
              OfflineNotice(link: link, here: s.capabilities.here, name: several ? phones.nameOf(session) : null),
              RListGroup(children: [
                RListRow(
                  title: '状态',
                  subtitle: statusLine(link),
                  dot: link.status == LinkStatus.online ? RDot.positive : RDot.none,
                ),
                ..._phoneRows(session),
                _colorRow(session),
              ]),
              const SizedBox(height: RungicTokens.spaceS),
              _removeRow(session),
              if (several) ...[
                const SizedBox(height: RungicTokens.spaceS),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs),
                  child: RNote('只移除这一台；其它手机照常连着。'),
                ),
              ],
              const SizedBox(height: RungicTokens.spaceM),
              _fold('高级', '连接端口、编号、换一个连接方式', _phoneAdvanced, () => setState(() => _phoneAdvanced = !_phoneAdvanced)),
              if (_phoneAdvanced && record != null) ..._phoneAdvancedSection(link, record),
            ],
          ),
        ),
      ],
    );
  }

  /// 连接方式 and 允许…使用 of [session].
  List<Widget> _phoneRows(PhoneSession session) {
    final link = session.link;
    return [
      RListRow(title: '连接方式', subtitle: _route(link)),
      RListRow(
        title: '允许${widget.services.capabilities.here}使用',
        subtitle: link.grants.isEmpty ? '无' : [for (final g in link.grants) _grantName(session, g)].join('、'),
      ),
    ];
  }

  Widget? _addRow(VoidCallback? add) => add == null
      ? null
      : RListRow(
          title: '添加手机',
          leading: const RIcon('plus', size: RungicTokens.iconL),
          accessory: RAccessory.chevron,
          onTap: add,
        );

  /// 颜色: the phone's mark in every list (several phones only), chosen from [phoneColors].
  Widget _colorRow(PhoneSession session) {
    final phones = widget.services.phones;
    final colors = RungicTheme.of(context).colors;
    final color = phones.colorOf(session);
    return RListRow(
      key: const ValueKey('phone-color'),
      title: '颜色',
      leading: RPhoneDot(color: colors.phone(color), size: RungicTokens.iconS),
      value: phoneColorName(color),
      accessory: RAccessory.chevron,
      onTap: () => showRChoiceSheet<String>(
        context,
        title: '${phones.nameOf(session)} 的颜色',
        current: color,
        choices: [
          for (final c in phoneColors)
            RChoice(c, phoneColorName(c),
                dot: colors.phone(c),
                subtitle: [
                  for (final other in phones.sessions)
                    if (!identical(other, session) && phones.colorOf(other) == c) phones.nameOf(other),
                ].map((name) => '$name 也用它').firstOrNull),
        ],
        onChosen: (c) => unawaited(phones.setColor(session, c)),
      ),
    );
  }

  /// 移除这台手机…, asked once before it goes.
  Widget _removeRow(PhoneSession session) {
    final here = widget.services.capabilities.here;
    if (_confirmRemove) {
      return RNotice(
        '$here不再连接这台手机；手机在线时也会忘掉$here。以后要用得重新配对。',
        tone: RTone.attention,
        action: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            RPillButton(label: '取消', compact: true, onPressed: () => setState(() => _confirmRemove = false)),
            const SizedBox(width: RungicTokens.spaceS),
            RPillButton(label: '移除', compact: true, negative: true, onPressed: () => unawaited(_forget(session))),
          ],
        ),
      );
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: RSecondaryButton(label: '移除这台手机…', negative: true, onPressed: () => setState(() => _confirmRemove = true)),
    );
  }

  /// 后台运行 (Android): whether Link may keep the link up with the screen off, and where the maker's
  /// own autostart switch is.
  List<Widget> _backgroundSection() {
    final care = widget.services.background;
    final info = care?.info;
    if (care == null || info == null) return const [];
    return [
      const SizedBox(height: RungicTokens.spaceS),
      const RSectionLabel('后台运行', inset: RungicTokens.spaceXs),
      RListGroup(children: [
        RListRow(
          title: '不受电池优化限制',
          subtitle: info.batteryExempt
              ? (widget.services.phones.sessions.length > 1
                  ? 'Rungic Link 不在屏幕上时也连着每台手机，来电和短信马上到'
                  : 'Rungic Link 不在屏幕上时也连着手机，来电和短信马上到')
              : '没有允许时，屏幕关上一阵后系统可能断开连接，来电和短信改由推送送到',
          value: info.batteryExempt ? '已允许' : '去设置',
          dot: info.batteryExempt ? RDot.positive : RDot.none,
          accessory: info.batteryExempt ? RAccessory.none : RAccessory.external,
          subtitleMaxLines: 3,
          onTap: info.batteryExempt ? null : () => unawaited(care.openBatterySettings()),
        ),
        if (info.autostart case final autostart?)
          RListRow(
            title: '自启动',
            subtitle: autostart,
            subtitleMaxLines: 4,
            accessory: RAccessory.external,
            onTap: () => unawaited(care.openAppSettings()),
          ),
        if (info.bubbles case final bubbles?)
          RListRow(
            key: const ValueKey('bubbles'),
            title: '对话泡泡',
            subtitle: '新短信在别的应用上面显示成圆形泡泡，点开就能看和回复',
            subtitleMaxLines: 2,
            value: switch (bubbles) {
              BubbleAccess.all => '已允许',
              BubbleAccess.selected => '选定的会话',
              BubbleAccess.none => '去打开',
              BubbleAccess.off => '系统里关着',
            },
            dot: bubbles == BubbleAccess.all ? RDot.positive : RDot.none,
            accessory: RAccessory.external,
            onTap: () => unawaited(care.openBubbleSettings()),
          ),
      ]),
    ];
  }

  /// A folded section: its name and what is in it, a chevron that turns down when open.
  Widget _fold(String title, String subtitle, bool open, VoidCallback toggle) {
    final c = RungicTheme.of(context).colors;
    return RListGroup(children: [
      RListRow(
        title: title,
        subtitle: subtitle,
        onTap: toggle,
        toggled: open,
        trailing: (_) => RIcon(open ? 'chevron-down' : 'chevron', size: RungicTokens.iconM, color: c.dim),
      ),
    ]);
  }

  List<Widget> _phoneAdvancedSection(PhoneLink link, PhoneRecord phone) {
    final s = widget.services;
    return [
      const RSectionLabel('连接', inset: RungicTokens.spaceXs),
      RListGroup(children: [
        RListRow(
          title: '连接端口',
          subtitle: '手机连上时会告诉${s.capabilities.here}；一般不用管',
          value: '${phone.portOrDefault}',
          valueMono: true,
        ),
      ]),
      const RSectionLabel('这台手机', inset: RungicTokens.spaceXs),
      RListGroup(children: [
        RListRow(
          title: '编号',
          subtitle: phone.name.trim().isEmpty || phoneName(phone.name) == phone.name.trim() ? null : '手机报的名字：${phone.name.trim()}',
          value: phone.id.substring(0, 16),
          valueMono: true,
        ),
      ]),
      const RSectionLabel('换一个连接方式', inset: RungicTokens.spaceXs),
      RField(
        controller: _address,
        label: '换一个地址',
        placeholder: '例如 192.168.1.20、[fd00::20] 或手机的主机名',
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => unawaited(_change(link)),
      ),
      const SizedBox(height: RungicTokens.spaceS),
      Wrap(
        spacing: RungicTokens.spaceS,
        runSpacing: RungicTokens.spaceS,
        children: [
          RPillButton(label: '改用这个地址', onPressed: typedAddress(_address.text) == null ? null : () => unawaited(_change(link))),
          if (phone.addresses.firstOrNull?.route != LinkRoute.lan)
            for (final advert in link.seenOnLan.take(1))
              RPillButton(
                label: '改用局域网（${advert.hosts.first}）',
                onPressed: () => unawaited(link.setAddress(PhoneAddress(advert.hosts.first, LinkRoute.lan))),
              ),
        ],
      ),
      const SizedBox(height: RungicTokens.spaceS),
      const Padding(
        padding: EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs),
        child: RNote('只用这里的方式连手机：连不上就显示不在线，不会自己换成别的网络。填手机的 IP 地址或主机名（局域网里的或 VPN 里的都行）。'),
      ),
    ];
  }

  List<Widget> _advancedSection() {
    final s = widget.services;
    return [
      RSectionLabel(s.capabilities.here, inset: RungicTokens.spaceXs),
      RListGroup(children: [
        RListRow(
          title: '编号',
          subtitle: '手机“已连接的电脑”里显示的就是它的开头',
          value: s.identity.id.substring(0, 16),
          valueMono: true,
        ),
      ]),
    ];
  }
}
