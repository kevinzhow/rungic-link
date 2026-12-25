import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

import '../app/phones.dart';
import '../app/sms_text.dart';
import '../protocol/models.dart';
import 'app.dart';
import 'phone_look.dart';
import 'shell.dart';
import 'sim_choice.dart';

/// 短信 over every paired phone (docs/123 “几台手机”): one list of every phone's conversations,
/// newest first, each marked with its phone (a number on two phones is two conversations); the
/// filters above it only narrow the list. The open conversation on the right with the composer
/// under it: a reply goes out on that conversation's phone. A new text goes out on the phone and
/// SIM the row above the number says (defaultPhoneSim; the person can change it). In a compact
/// window one at a time: the list, then the open conversation over it (返回 or the system's back
/// closes it); widening the window shows both again, the same conversation open.
class SmsPage extends StatefulWidget {
  const SmsPage({required this.services, this.initialAddress, this.initialPhone, this.composing = false,
                 this.clock = DateTime.now, super.key});

  final Services services;

  /// Renders and tests: the conversation open at first, on [initialPhone] (else the first phone
  /// that has it).
  final String? initialAddress;
  final PhoneSession? initialPhone;

  /// Renders and tests: start writing a new text.
  final bool composing;

  /// Now, for the list's times (tests pin it).
  final DateTime Function() clock;

  @override
  State<SmsPage> createState() => _SmsPageState();
}

class _SmsPageState extends State<SmsPage> {
  final _text = TextEditingController();
  final _to = TextEditingController();
  late String? _address = widget.initialAddress;
  PhoneSession? _phone;

  /// Writing to a number that has no conversation yet: the 收件人 field shows.
  late bool _composing = widget.composing;
  bool _sending = false;

  /// The SIM the person chose for this conversation (null: the phone's default). Until they choose,
  /// a reply goes out on the SIM the latest received text came in on ([_replySim]).
  String? _account;
  bool _accountChosen = false;

  /// A new text: the phone and SIM the person chose; until then [defaultPhoneSim].
  PhoneSim? _route;
  String? _sendProblem;

  Phones get _phones => widget.services.phones;

  /// Link on screen or not, for [_tellViewing].
  late final AppLifecycleListener _screen;
  bool _onScreen = switch (WidgetsBinding.instance.lifecycleState) {
    null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
    _ => false,
  };

  /// Which conversation is on view, to its phone (SmsCenter.viewing): the open one, while 短信 is the
  /// page on view and Link is on screen.
  void _tellViewing() {
    final section = LinkNav.maybeOf(context)?.section;
    final shown = _onScreen && (section == null || section == Section.sms) ? _address : null;
    for (final session in _phones.sessions) {
      session.sms.viewing = identical(session, _phone) ? shown : null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tellViewing();
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _tellViewing();
  }

  @override
  void initState() {
    super.initState();
    _screen = AppLifecycleListener(
      onShow: () => setState(() => _onScreen = true),
      onHide: () => setState(() => _onScreen = false),
    );
    _phone = widget.initialPhone ?? (_address == null ? null : _sessionWith(_address!));
    _phones.addListener(_takeOpening);
    // refresh() notifies at once; the sidebar listening to it may be building in this same frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _takeOpening();
      for (final session in _phones.sessions) {
        unawaited(session.sms.refresh());
      }
      if ((_phone, _address) case (final phone?, final address?)) unawaited(phone.sms.open(address));
    });
  }

  /// The first phone with a conversation with [address].
  PhoneSession? _sessionWith(String address) =>
      _phones.sessions.where((s) => s.sms.threads.any((t) => t.address == address)).firstOrNull ?? _phones.sessions.firstOrNull;

  /// A tap on a text's notification shows its conversation, on its phone (SmsCenter.opening).
  void _takeOpening() {
    if (!mounted) return;
    for (final session in _phones.sessions) {
      if (session.sms.takeOpening() case final address?) _select(session, address);
    }
  }

  @override
  void dispose() {
    _phones.removeListener(_takeOpening);
    _screen.dispose();
    for (final session in _phones.sessions) {
      session.sms.viewing = null;
    }
    _text.dispose();
    _to.dispose();
    super.dispose();
  }

  void _select(PhoneSession phone, String address) {
    setState(() {
      _phone = phone;
      _address = address;
      _composing = false;
      _sendProblem = null;
      _account = null;
      _accountChosen = false;
    });
    unawaited(phone.sms.open(address));
  }

  void _newMessage() => setState(() {
    _composing = true;
    _address = null;
    _phone = null;
    _route = null;
    _to.clear();
    _sendProblem = null;
  });

  /// Compact: back from the conversation (or the new message) to the list.
  void _back() => setState(() {
    _address = null;
    _phone = null;
    _composing = false;
    _sendProblem = null;
  });

  List<VoiceAccount> _simsOf(PhoneSession phone) => smsSims(phone.link.device?.sims ?? const [], phone.calls.accounts);

  /// The SIM a reply goes out on: the person's choice, else the one the latest received text in this
  /// conversation came in on (when the phone still has it), else the phone's default.
  String? _replySim(PhoneSession phone, List<SmsMessage>? messages) {
    if (_accountChosen) return _account;
    final received = messages?.where((m) => m.incoming && m.subscription != null).lastOrNull;
    if (received == null) return null;
    return _simsOf(phone).where((s) => s.subscription == received.subscription).firstOrNull?.id;
  }

  /// Where a new text to the number typed goes out now.
  PhoneSim? get _newRoute => _route ?? defaultPhoneSim(_phones, PhoneUse.sms, number: _to.text, history: _latestWith);

  /// The phone whose conversation with [number] is the newest.
  PhoneSession? _latestWith(String number) {
    PhoneSession? best;
    DateTime? when;
    for (final session in _phones.sessions) {
      for (final thread in session.sms.threads) {
        if (!sameNumber(thread.address, number)) continue;
        if (when == null || thread.last.date.isAfter(when)) {
          best = session;
          when = thread.last.date;
        }
      }
    }
    return best;
  }

  Future<void> _send() async {
    final to = _composing ? _to.text.trim() : _address;
    final text = _text.text.trim();
    final route = _composing ? _newRoute : null;
    final phone = _composing ? route?.session : _phone;
    if (to == null || to.isEmpty || text.isEmpty || _sending || phone == null) return;
    setState(() => _sending = true);
    final account = _composing ? route!.sim : _replySim(phone, phone.sms.conversations[_address]);
    final sim = _simsOf(phone).where((a) => a.id == account).firstOrNull;
    final problem = await phone.sms.send(to, text, subscription: sim?.subscription);
    if (!mounted) return;
    // A reply is a use of its phone too: the next new text starts there (the first default, docs/123 “几台手机”).
    if (problem == null && phone.id != null) unawaited(_phones.used(PhoneUse.sms, route?.route ?? PhoneRoute(phone.id!, account)));
    setState(() {
      _sending = false;
      _sendProblem = problem == null ? null : '没有发出：${problem.message.isEmpty ? problem : problem.message}';
      if (problem == null) {
        _text.clear();
        if (_composing) {
          _composing = false;
          _phone = phone;
          _address = to;
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    final width = RungicWidth.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_phones, _phones.activity]),
      builder: (context, _) {
        final phone = _phone != null && _phones.sessions.contains(_phone) ? _phone : null;
        final list = Column(
          key: const ValueKey('sms-list'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RPageHeader(
              title: '短信',
              actions: [RIconButton(icon: 'compose', label: '新短信', onPressed: _newMessage)],
            ),
            PhoneFilters(services: widget.services, use: PhoneUse.sms),
            Expanded(child: _threads()),
          ],
        );
        final messages = phone == null || _address == null ? null : phone.sms.conversations[_address];
        if (width == RungicWidth.compact) {
          final open = (_address != null && phone != null) || _composing;
          final section = LinkNav.maybeOf(context)?.section;
          return PopScope(
            // The system's back closes the conversation first, while 短信 is the page on view.
            canPop: !open || (section != null && section != Section.sms),
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && open) _back();
            },
            child: AnimatedSwitcher(
              duration: RungicTokens.slide,
              child: open
                  ? KeyedSubtree(key: const ValueKey('sms-conversation'), child: _conversation(phone, messages, compact: true))
                  : list,
            ),
          );
        }
        return LayoutBuilder(
          builder: (context, constraints) => Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: RungicWidth.listWidth(constraints.maxWidth, width), child: list),
              Container(width: RungicTokens.hairline, color: c.line),
              Expanded(
                child: KeyedSubtree(key: const ValueKey('sms-conversation'), child: _conversation(phone, messages)),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _threads() {
    final only = _phones.filter(PhoneUse.sms);
    final shown = [for (final s in _phones.sessions) if (only == null || identical(only, s)) s];
    final entries = [
      for (final session in shown)
        for (final thread in session.sms.threads) (session, thread),
    ]..sort((a, b) => b.$2.last.date.compareTo(a.$2.last.date));
    if (entries.isEmpty) {
      final loading = shown.any((s) => s.sms.loading);
      return loading ? const REmptyState(busy: true, message: '正在读取短信…') : const REmptyState(icon: 'message', message: '手机里最近没有短信');
    }
    final now = widget.clock();
    final several = _phones.sessions.length > 1;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(RungicTokens.spaceS, 0, RungicTokens.spaceS, RungicTokens.spaceL),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (session, thread) in entries) ...[
            Builder(builder: (context) {
              final current = identical(session, _phone) && thread.address == _address && !_composing;
              return _ThreadRow(
                key: ValueKey('thread-${session.id}-${thread.address}'),
                sender: session.sms.sender(thread.address),
                when: smsWhen(thread.last.date, now),
                sim: switch (simName(thread.last.subscription, _simsOf(session))) { final name? => simTag(name), null => null },
                phone: several ? phoneMark(context, _phones, session, onStrong: current && RungicWidth.of(context) != RungicWidth.compact) : null,
                phoneName: several ? _phones.nameOf(session) : null,
                unread: thread.unread,
                code: thread.last.incoming ? verificationCode(thread.last.text) : null,
                current: current && RungicWidth.of(context) != RungicWidth.compact,
                onTap: () => _select(session, thread.address),
                onCopy: _copy,
              );
            }),
            const SizedBox(height: RungicTokens.spaceXxs),
          ],
        ],
      ),
    );
  }

  Future<void> _copy(String code) => widget.services.native.pasteboard.writeText(code);

  Widget _conversation(PhoneSession? phone, List<SmsMessage>? messages, {bool compact = false}) {
    final t = RungicTheme.of(context);
    final address = _address;
    if ((address == null || phone == null) && !_composing) {
      return REmptyState(
        icon: 'message',
        message: '选一个会话，或写一条新短信',
        action: RPillButton(label: '新短信', icon: 'compose', onPressed: _newMessage),
      );
    }
    final back = compact ? RIconButton(icon: 'back', label: '返回短信列表', onPressed: _back) : null;
    final route = _composing ? _newRoute : null;
    final from = _composing ? route?.session : phone;
    final online = from != null && phoneOnline(from);
    final several = _phones.sessions.length > 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_composing) ...[
          RPageHeader(title: '新短信', leading: back),
          Padding(
            padding: const EdgeInsets.fromLTRB(RungicTokens.gutter, RungicTokens.spaceS, RungicTokens.gutter, RungicTokens.spaceS),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (several) ...[
                  PhoneSimRow(
                    services: widget.services,
                    use: PhoneUse.sms,
                    value: route,
                    lastUsed: _route == null && route != null && usedLast(_phones, PhoneUse.sms, route) &&
                        _latestWith(_to.text) == null,
                    onChanged: (p) => setState(() => _route = p),
                  ),
                  const SizedBox(height: RungicTokens.spaceS),
                ],
                RField(
                  controller: _to,
                  label: '收件人',
                  placeholder: '收件人号码',
                  autofocus: true,
                  keyboardType: TextInputType.phone,
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9+ \-]'))],
                  onChanged: (_) => setState(() {}),
                ),
              ],
            ),
          ),
        ] else if (phone!.sms.sender(address!) case final sender)
          // 华为, and under it the number it came from; whose conversation it is beside them.
          RPageHeader(
            title: sender.title,
            subtitle: sender.named ? sender.number : null,
            leading: back,
            actions: [
              if (several) Padding(padding: const EdgeInsets.only(right: RungicTokens.spaceM), child: phoneMark(context, _phones, phone)),
            ],
          ),
        if (!_composing && !online && from != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(RungicTokens.gutter, 0, RungicTokens.gutter, RungicTokens.spaceS),
            child: RNotice(
              '${_phones.nameOf(from)} 离线：这里是上次读到的短信。连上后才能回复。',
              tone: RTone.attention,
              action: RPillButton(label: '重试', compact: true, onPressed: from.link.connectNow),
            ),
          ),
        if (_composing || phone == null ? null : phone.sms.readProblems[address] case final problem?)
          Padding(
            padding: const EdgeInsets.fromLTRB(RungicTokens.gutter, 0, RungicTokens.gutter, RungicTokens.spaceS),
            child: RNote(switch (problem.code) {
              'unavailable' => '手机上的 Rungic 要更新后，才能把这里的短信标为已读',
              _ => '没能在手机上标为已读：${problem.message.isEmpty ? problem : problem.message}',
            }),
          ),
        Container(height: RungicTokens.hairline, color: t.colors.line),
        Expanded(
          child: _composing
              ? const SizedBox.shrink()
              : messages == null
              ? const REmptyState(busy: true, message: '正在读取…')
              : _messages(phone!, messages),
        ),
        if (_sendProblem case final problem?)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: RungicTokens.gutter),
            child: RNote(problem, tone: RTone.negative),
          ),
        // Several phones: which one it goes out from (and its SIM). One phone: its SIMs as before.
        if (!_composing && phone != null && several)
          Padding(
            padding: const EdgeInsets.fromLTRB(RungicTokens.gutter, RungicTokens.spaceS, RungicTokens.gutter, 0),
            child: _replyRow(phone, messages),
          )
        else if (!several && from != null && _simsOf(from).length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(RungicTokens.gutter, RungicTokens.spaceS, RungicTokens.gutter, 0),
            child: SimChoice(
              accounts: _simsOf(from),
              sims: from.link.device?.sims ?? const [],
              value: _composing ? route?.sim : _replySim(from, messages),
              sms: true,
              onChanged: (id) => setState(() {
                if (_composing) {
                  _route = PhoneSim(from, id, _simsOf(from).where((a) => a.id == id).firstOrNull?.label);
                } else {
                  _account = id;
                  _accountChosen = true;
                }
              }),
            ),
          ),
        Padding(
          padding: const EdgeInsets.all(RungicTokens.spaceL),
          child: RField(
            controller: _text,
            label: '短信内容',
            placeholder: from == null ? '没有在线的手机' : online ? '短信' : '${_phones.nameOf(from)} 离线',
            bar: true,
            maxLines: 5,
            enabled: !_sending && online,
            textInputAction: TextInputAction.send,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _send(),
            trailing: _sending
                ? const Padding(padding: EdgeInsets.all(RungicTokens.spaceM), child: RBusyRing())
                : RCircleButton(
                    icon: 'send',
                    label: '发送',
                    onPressed: !online || _text.text.trim().isEmpty || (_composing && _to.text.trim().isEmpty) ? null : _send,
                  ),
          ),
        ),
      ],
    );
  }

  Widget _messages(PhoneSession phone, List<SmsMessage> messages) {
    final sims = _simsOf(phone);
    return ListView(
      reverse: true,
      padding: const EdgeInsets.symmetric(horizontal: RungicTokens.gutter, vertical: RungicTokens.spaceL),
      children: [
        for (final message in messages.reversed)
          Padding(
            padding: const EdgeInsets.only(top: RungicTokens.spaceS),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                RBubble(
                  text: message.text,
                  mine: !message.incoming,
                  // Which SIM it came in on, when the phone has more than one: 「中国移动 · 00:40」.
                  time: [if (message.incoming) ?simName(message.subscription, sims), _when(message.date)].join(' · '),
                ),
                if (message.incoming ? verificationCode(message.text) : null case final code?)
                  Padding(
                    // Under the time, in line with it.
                    padding: const EdgeInsets.fromLTRB(RungicTokens.spaceS, RungicTokens.spaceXs, 0, 0),
                    child: Align(alignment: Alignment.centerLeft, child: CopyCodeButton(code: code, onCopy: _copy)),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  /// 「从 Pixel 9 回复 · 中国联通」: always this conversation's phone; the SIM as before (the one the
  /// latest text came in on), changed here only when the phone has more than one.
  Widget _replyRow(PhoneSession phone, List<SmsMessage>? messages) {
    final sims = _simsOf(phone);
    final listed = phone.link.device?.sims ?? const <Sim>[];
    final value = _replySim(phone, messages);
    final choices = [
      RChoice<String?>(null, defaultSimLabel(listed, sms: true),
          subtitle: listed.any((s) => s.defaultSms) ? null : '按手机设置里选的卡'),
      for (final account in sims) RChoice<String?>(account.id, account.label),
    ];
    final current = choices.where((c) => c.value == value).firstOrNull ?? choices.first;
    final several = sims.length > 1;
    return RListGroup(children: [
      RListRow(
        key: const ValueKey('reply-from'),
        title: '从 ${_phones.nameOf(phone)} 回复',
        leading: phoneDot(context, _phones, phone),
        value: several ? current.title : sims.firstOrNull?.label,
        accessory: several ? RAccessory.chevron : RAccessory.none,
        enabled: phoneOnline(phone),
        onTap: !several || !phoneOnline(phone) ? null : () => showRChoiceSheet<String?>(
          context,
          title: '用哪张卡发',
          choices: choices,
          current: current.value,
          onChosen: (id) => setState(() {
            _account = id;
            _accountChosen = true;
          }),
        ),
      ),
    ]);
  }

  String _when(DateTime date) {
    final now = widget.clock();
    String two(int v) => v.toString().padLeft(2, '0');
    final time = '${two(date.hour)}:${two(date.minute)}';
    if (date.year == now.year && date.month == now.month && date.day == now.day) return time;
    return '${date.month}月${date.day}日 $time';
  }
}

/// A conversation in the list: who sent it (bold with a dot before it while unread) and the compact
/// time; under it the latest message, its phone's mark (with several phones), the SIM's tag (only
/// with more than one SIM) and, for a
/// verification code, 复制. The open conversation has the strong fill, so it never looks like the
/// row under the pointer, whose fill is light.
class _ThreadRow extends StatelessWidget {
  const _ThreadRow({
    required this.sender,
    this.phone,
    this.phoneName,
    super.key,
    required this.when,
    required this.unread,
    required this.current,
    required this.onTap,
    required this.onCopy,
    this.sim,
    this.code,
  });

  final SmsSender sender;

  /// Whose conversation it is (RPhoneMark), with several phones.
  final Widget? phone;
  final String? phoneName;
  final String when;
  final String? sim;
  final int unread;
  final String? code;
  final bool current;
  final VoidCallback onTap;
  final Future<void> Function(String code) onCopy;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final radius = BorderRadius.circular(RungicTokens.radiusItem);
    final hover = c.hover(c.background, c.fill2);
    final ink = current ? c.strongInk : c.text;
    final inkDim = current ? c.strongDim : c.dim;
    return RPressable(
      onTap: onTap,
      radius: radius,
      selected: current,
      semanticLabel: [
        sender.title,
        if (sender.named) sender.number,
        sender.preview,
        ?phoneName,
        when,
        if (unread > 0) '$unread 条未读',
      ].join('，'),
      builder: (context, visual) => AnimatedContainer(
        duration: RungicTokens.quick,
        padding: const EdgeInsets.fromLTRB(RungicTokens.spaceXs, RungicTokens.spaceS, RungicTokens.spaceM, RungicTokens.spaceS),
        decoration: BoxDecoration(
          borderRadius: radius,
          // Clear is the hover colour at alpha 0: the fade in and out is in that colour (a1b2ddd).
          color: switch (visual) {
            _ when current => c.strong,
            RVisual.pressed => c.fill2,
            RVisual.hover => hover,
            _ => rungicClear(hover),
          },
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: RungicTokens.spaceL,
              height: RungicTokens.bodyLine,
              child: unread > 0
                  ? Center(
                      child: Container(
                        width: RungicTokens.dot,
                        height: RungicTokens.dot,
                        decoration: BoxDecoration(shape: BoxShape.circle, color: ink),
                      ),
                    )
                  : null,
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ExcludeSemantics(
                    child: Row(
                      children: [
                        // The title takes what the time leaves: the time is never longer than 2025/12/20.
                        Expanded(
                          child: Text(sender.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                                      style: t.text(RungicTokens.body, color: ink,
                                                    weight: unread > 0 ? RungicTokens.weightStrong : RungicTokens.weightRegular)),
                        ),
                        const SizedBox(width: RungicTokens.spaceS),
                        Text(when, style: t.text(RungicTokens.label, color: inkDim, tabular: true)),
                      ],
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: ExcludeSemantics(
                          child: Text(sender.preview, maxLines: 1, overflow: TextOverflow.ellipsis,
                                      style: t.text(RungicTokens.label, color: inkDim)),
                        ),
                      ),
                      if (phone case final phone?) ...[
                        const SizedBox(width: RungicTokens.spaceS),
                        ExcludeSemantics(child: phone),
                      ],
                      if (sim case final sim?) ...[
                        SizedBox(width: phone == null ? RungicTokens.spaceS : RungicTokens.spaceXs),
                        ExcludeSemantics(child: RTag(sim, onStrong: current)),
                      ],
                      if (code case final code?) ...[
                        const SizedBox(width: RungicTokens.spaceS),
                        CopyCodeButton(code: code, onCopy: onCopy, onStrong: current),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「复制 175343」: puts a verification code on the clipboard and says 已复制 (positive, with a tick)
/// for a moment. In a row it takes the click itself: the conversation does not open. As high as a
/// label line, so a row with a code is as high as any other.
class CopyCodeButton extends StatefulWidget {
  const CopyCodeButton({required this.code, required this.onCopy, this.onStrong = false, super.key});

  final String code;
  final Future<void> Function(String code) onCopy;

  /// In the selected row.
  final bool onStrong;

  /// How long 已复制 stays.
  static const shown = Duration(milliseconds: 1500);

  @override
  State<CopyCodeButton> createState() => _CopyCodeButtonState();
}

class _CopyCodeButtonState extends State<CopyCodeButton> {
  Timer? _copied;

  @override
  void dispose() {
    _copied?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await widget.onCopy(widget.code);
    if (!mounted) return;
    _copied?.cancel();
    setState(() => _copied = Timer(CopyCodeButton.shown, () {
      if (mounted) setState(() {});
    }));
  }

  @override
  Widget build(BuildContext context) {
    final copied = _copied?.isActive ?? false;
    return RInlineButton(
      label: copied ? '已复制' : '复制 ${widget.code}',
      icon: copied ? 'check' : null,
      color: copied ? RungicTheme.of(context).colors.positive : null,
      onStrong: widget.onStrong,
      onPressed: _copy,
    );
  }
}
