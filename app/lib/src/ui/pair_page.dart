import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

import '../protocol/connection.dart';
import '../protocol/models.dart';
import '../protocol/pairing.dart';
import '../protocol/phone_link.dart';
import '../protocol/store.dart';
import '../protocol/wire.dart';
import 'app.dart';

/// Pairing (docs/123 §4): pick the phone (found on the LAN, or by address), compare six digits,
/// wait for the phone's “一致”. One primary action per step. An address typed without a port may be a
/// host with several phones: then a list of them comes first.
///
/// [adding]: 添加手机 from the phone menu (docs/123 “几台手机”), beside the phone in use, which
/// stays connected: titled 添加手机 with 取消, the phones already paired listed as 已添加 and not
/// offered. [onDone]: paired, or 取消.
class PairPage extends StatefulWidget {
  const PairPage({required this.services, this.adding = false, this.onDone, this.port = defaultPort, super.key});

  final Services services;
  final bool adding;
  final VoidCallback? onDone;

  /// Where an address typed without a port is asked; tests have their gateway on a free one.
  final int port;

  @override
  State<PairPage> createState() => _PairPageState();
}

enum _Step { choose, list, connecting, compare, waiting }

class _PairPageState extends State<PairPage> {
  final _address = TextEditingController();
  _Step _step = _Step.choose;
  PendingPairing? _pending;
  String? _problem;
  bool _typing = false;

  /// The host typed and its phones, while there are several to pick from.
  String _host = '';
  List<HostPhone> _phones = const [];

  @override
  void dispose() {
    _pending?.cancel();
    final phones = widget.services.phones;
    scheduleMicrotask(() => phones.pairing = false);     // not while the tree is being torn down
    _address.dispose();
    super.dispose();
  }

  /// A pairing is under way from connecting until it ends (Phones.pairing).
  set _underWay(bool on) => widget.services.phones.pairing = on;

  /// Where a phone is picked: the host's list while there is one.
  _Step get _picking => _phones.isEmpty ? _Step.choose : _Step.list;

  void _connecting() {
    _underWay = true;
    setState(() {
      _step = _Step.connecting;
      _problem = null;
    });
  }

  void _failed(Object error) {
    _underWay = false;
    setState(() {
      _step = _picking;
      _problem = pairingProblem(error);
    });
  }

  /// What was typed (§2): used as typed, nothing else is tried. With a port it is that phone; without
  /// one its host is asked for its phones first, and the person picks when there are several (§4).
  Future<void> _connect(PhoneAddress address) async {
    if (address.port case final port?) return _start(Endpoint(address.host, port, route: address.route));
    final endpoint = Endpoint(address.host, widget.port, route: address.route);
    _connecting();
    final List<HostPhone> phones;
    try {
      phones = await phonesAt(endpoint, widget.services.identity);
    } on Object catch (error) {
      if (mounted) _failed(error);
      return;
    }
    if (!mounted) return;
    switch (phones) {
      case []:
        return _start(endpoint);
      case [final only]:
        return _start(Endpoint(address.host, only.port, route: address.route), phoneId: only.phoneId);
      default:
        _underWay = false;
        setState(() {
          _step = _Step.list;
          _host = address.host;
          _phones = phones;
        });
    }
  }

  /// Back from the host's list to the address.
  void _leaveList() => setState(() {
    _step = _Step.choose;
    _phones = const [];
    _problem = null;
  });

  /// [phoneId]: the phone picked from its host's list; another one there is not paired with.
  Future<void> _start(Endpoint endpoint, {String? phoneId}) async {
    _connecting();
    try {
      final pending = await PendingPairing.start(endpoint, widget.services.identity,
          expect: phoneId, name: await _computerName(), platform: widget.services.capabilities.platform);
      if (!mounted) return pending.cancel();             // the page was left: nobody here to compare
      _pending = pending;
      unawaited(pending.ended.then((error) {
        final open = _step == _Step.compare || _step == _Step.waiting;
        if (mounted && identical(_pending, pending) && open && error != null) _failed(error);
      }));
      setState(() => _step = _Step.compare);
    } on Object catch (error) {
      if (mounted) _failed(error);
    }
  }

  Future<void> _confirm() async {
    final pending = _pending;
    if (pending == null) return;
    setState(() => _step = _Step.waiting);
    try {
      final paired = await pending.confirm();
      await widget.services.phones.adopt(paired);        // a new phone joins the others and is shown
      _underWay = false;                                 // the link's own service takes over
      widget.onDone?.call();
    } on Object catch (error) {
      if (mounted) _failed(error);
    }
  }

  void _cancel() {
    _pending?.cancel();
    _pending = null;
    _underWay = false;
    setState(() => _step = _picking);
  }

  /// The name the phone shows for this device (§4 pair.begin): Android's device name, else the
  /// host name.
  Future<String> _computerName() async {
    final named = (await widget.services.native.deviceName())?.trim() ?? '';
    if (named.isNotEmpty) return named;
    final host = Platform.localHostname.replaceAll(RegExp(r'\.local$'), '');
    return host.isEmpty || host == 'localhost' ? widget.services.capabilities.here : host;
  }


  /// At any width one column, no wider than a form reads well (a phone's whole width, centred in a
  /// wider window).
  @override
  Widget build(BuildContext context) => PopScope(
    // The system's back leaves the host's list first.
    canPop: _step != _Step.list,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && _step == _Step.list) _leaveList();
    },
    child: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: RungicTokens.formWidth),
        child: _page(context),
      ),
    ),
  );

  Widget _page(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (_step == _Step.list)
        RPageHeader(
          title: '$_host 上的手机',
          leading: RIconButton(icon: 'back', label: '返回填地址', onPressed: _leaveList),
        )
      else
        RPageHeader(
          title: widget.adding ? '添加手机' : '连接手机',
          actions: [
            if (widget.adding && _step == _Step.choose) RPillButton(label: '取消', compact: true, onPressed: widget.onDone),
          ],
        ),
      Expanded(
        child: switch (_step) {
          _Step.connecting => const REmptyState(busy: true, message: '正在连接手机…'),
          _Step.waiting => _waiting(context),
          _ => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(RungicTokens.groupMargin, 0, RungicTokens.groupMargin, RungicTokens.spaceXl),
            child: switch (_step) {
              _Step.compare => _compare(context),
              _Step.list => _list(),
              _ => _choose(context),
            },
          ),
        },
      ),
    ],
  );

  /// The phones on the host typed, by port as its gateway lists them. Two by one name show their ports.
  Widget _list() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (_problem case final problem?) ...[
        RNotice(problem, tone: RTone.negative),
        const SizedBox(height: RungicTokens.spaceS),
      ],
      RListGroup(children: [
        for (final phone in _phones) _listed(phone, Endpoint(_host, phone.port)),
      ]),
    ],
  );

  Widget _listed(HostPhone phone, Endpoint endpoint) {
    final name = phoneName(phone.name);
    final paired = widget.services.phones.byId(phone.phoneId) != null;
    final free = phone.connected && !paired;
    return RListRow(
      key: ValueKey('host-phone-${phone.phoneId}'),
      title: name,
      titleMaxLines: 2,
      subtitle: _phones.where((p) => phoneName(p.name) == name).length > 1 ? '$endpoint' : null,
      leading: const RIcon('phone', size: RungicTokens.iconL),
      value: paired ? '已添加' : free ? null : '没连着网关',
      accessory: free ? RAccessory.chevron : RAccessory.none,
      enabled: free,
      onTap: free ? () => _start(endpoint, phoneId: phone.phoneId) : null,
    );
  }

  Widget _choose(BuildContext context) => ValueListenableBuilder<List<PhoneAdvert>>(
    valueListenable: widget.services.discovery.adverts,
    builder: (context, adverts, _) {
      final typing = _typing || adverts.isEmpty;
      final typed = typedAddress(_address.text);
      // Phones already paired here (by the id their adverts carry, §2): listed, not offered again.
      final paired = {for (final s in widget.services.phones.sessions) ?s.link.phone?.idPrefix};
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs),
            // 网关模式 (docs/123 §10): pairing is always open, the digits pop up on the phone by themselves.
            child: RNote('在这里选这台手机，两边会显示同一串数字。用网关模式的手机会自己弹出来；其他手机先在手机上打开配对页面。'),
          ),
          const SizedBox(height: RungicTokens.spaceL),
          if (_problem case final problem?) ...[
            RNotice(problem, tone: RTone.negative),
            const SizedBox(height: RungicTokens.spaceS),
          ],
          if (adverts.isNotEmpty) ...[
            const RSectionLabel('局域网里的手机', inset: RungicTokens.spaceXs),
            RListGroup(children: [
              for (final advert in adverts)
                if (widget.adding && paired.contains(advert.idPrefix))
                  RListRow(
                    title: phoneName(advert.name),
                    subtitle: advert.hosts.firstOrNull ?? '',
                    leading: const RIcon('phone', size: RungicTokens.iconL),
                    value: '已添加',
                    enabled: false,
                  )
                else
                  RListRow(
                    title: phoneName(advert.name),
                    subtitle: advert.hosts.firstOrNull ?? '',
                    leading: const RIcon('phone', size: RungicTokens.iconL),
                    accessory: RAccessory.chevron,
                    onTap: advert.hosts.isEmpty
                        ? null
                        : () => _start(Endpoint(advert.hosts.first, advert.port, route: LinkRoute.lan)),
                  ),
            ]),
            const SizedBox(height: RungicTokens.spaceL),
          ],
          if (adverts.isEmpty && widget.services.discovery.failure.value == null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs),
              child: Row(children: [
                const RBusyRing(),
                const SizedBox(width: RungicTokens.spaceM),
                Expanded(child: Text('正在局域网里找手机…', style: RungicTheme.of(context).text(RungicTokens.label, color: RungicTheme.of(context).colors.dim))),
              ]),
            ),
            const SizedBox(height: RungicTokens.spaceL),
          ],
          if (typing) ...[
            const RSectionLabel('用地址连接', inset: RungicTokens.spaceXs),
            RField(
              controller: _address,
              label: '手机地址',
              placeholder: '例如 192.168.1.20、[fd00::20] 或手机的主机名',
              inputFormatters: [FilteringTextInputFormatter.deny(RegExp(r'\s'))],
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => typed == null ? null : _connect(typed),
            ),
            const SizedBox(height: RungicTokens.spaceM),
            RPrimaryButton(label: '连接', expand: true, onPressed: typed == null ? null : () => _connect(typed)),
          ] else
            Align(
              alignment: Alignment.centerLeft,
              child: RPillButton(label: '用地址或主机名连接', onPressed: () => setState(() => _typing = true)),
            ),
          if (widget.services.discovery.failure.value != null) ...[
            const SizedBox(height: RungicTokens.spaceM),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs),
              child: RNote('没能在局域网里找手机（也许没有“本地网络”权限），可以直接填地址。', tone: RTone.attention),
            ),
          ],
        ],
      );
    },
  );

  Widget _compare(BuildContext context) {
    final t = RungicTheme.of(context);
    final pending = _pending!;
    final code = pending.code;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: RungicTokens.spaceL),
        Text(phoneName(pending.info.name), textAlign: TextAlign.center, style: t.text(RungicTokens.title)),
        Text(pending.endpoint.host, textAlign: TextAlign.center, style: t.text(RungicTokens.label, color: t.colors.dim)),
        const SizedBox(height: RungicTokens.space3xl),
        Semantics(
          label: '配对数字 ${code.split('').join(' ')}',
          child: ExcludeSemantics(
            child: Text('${code.substring(0, 3)} ${code.substring(3)}', textAlign: TextAlign.center,
                        style: t.text(RungicTokens.heading, mono: true, tabular: true)),
          ),
        ),
        const SizedBox(height: RungicTokens.space3xl),
        Text('和手机上显示的数字一致吗？一致的话两边都点“一致”。', textAlign: TextAlign.center, style: t.text(RungicTokens.callout)),
        const SizedBox(height: RungicTokens.spaceXl),
        RPrimaryButton(label: '一致', expand: true, onPressed: _confirm),
        const SizedBox(height: RungicTokens.spaceS),
        RSecondaryButton(label: '不一致', expand: true, onPressed: _cancel),
      ],
    );
  }

  Widget _waiting(BuildContext context) => REmptyState(
    busy: true,
    message: '等手机上点“一致”…',
    action: RSecondaryButton(label: '取消', onPressed: _cancel),
  );
}

/// Why pairing did not happen, in plain words (docs/123 §4). The phone may be any phone running
/// Rungic Link, so `not_pairing` names no page of one phone: only that its pairing page is not open.
String pairingProblem(Object error) => switch (error) {
  LinkError(code: 'not_pairing') => '手机没有打开配对页面，请在手机上打开后再试。',
  // The gateway's two reasons (docs/123 §4): three failures pause pairing; one pairing at a time.
  LinkError(code: 'busy', :final message) when message.startsWith('too many') => '手机暂停了配对（失败次数太多），10 分钟后再试。',
  LinkError(code: 'busy') => '手机正在和另一台设备配对，等它结束再试。',
  LinkError(code: 'superseded') => '这次配对已经由新的一次接替。',
  // 网关模式 (docs/123 §10): pairing is always open, but only while the phone is connected to its gateway.
  LinkError(code: 'unavailable') => '手机现在没连着网关，配不了：等它连回网关再试。',
  LinkError(code: 'rejected') => '手机上选了“不一致”或超时，没有配对。',
  LinkError(code: 'bad_commit') => '配对数据对不上，没有配对。',
  LinkError(code: 'wrong_phone') => '连上的不是同一台手机，没有配对。',
  final LinkError e => '没有配对：$e',
  SocketException(:final message) => '连不上手机：$message',
  HandshakeException() => '连不上手机：TLS 握手失败',
  _ => '没有配对：$error',
};
