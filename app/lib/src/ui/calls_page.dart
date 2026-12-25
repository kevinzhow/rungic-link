import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

import '../app/audio_debug.dart';
import '../app/phones.dart';
import '../app/recent_calls.dart';
import '../app/sms_text.dart';
import '../protocol/models.dart';
import 'app.dart';
import 'phone_look.dart';

String callStateLabel(CallState state) => switch (state) {
  CallState.ringing => '来电',
  CallState.dialing => '正在拨号…',
  CallState.active => '通话中',
  CallState.holding => '已保持',
  CallState.ended => '已结束',
};

/// How long a call has lasted: 04:12, 1:04:12.
String callClock(Duration d) {
  String two(int v) => v.toString().padLeft(2, '0');
  final h = d.inHours;
  return h > 0 ? '$h:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}' : '${two(d.inMinutes)}:${two(d.inSeconds % 60)}';
}

String callNumber(Call call) => call.number.isEmpty ? '未知号码' : call.number;

/// CallBar's and CallPanel's state for a phone call: the ring while dialling or while the sound is
/// still on its way here.
RCallMode callMode(Call call, {bool waiting = false}) => switch (call.state) {
  CallState.ringing => RCallMode.ringing,
  CallState.dialing => RCallMode.connecting,
  CallState.holding => RCallMode.holding,
  CallState.active || CallState.ended => RCallMode.active,
};

/// 电话 over every paired phone (docs/123 “几台手机”): the calls this computer saw on the left, every
/// phone's in one list, each marked with its phone (the filters above only narrow it; 回拨 uses
/// the call's own phone); on the right the dial pad with the phone and SIM to call from
/// (defaultPhoneSim), or the calls going on, on whichever phone (CallPanel: who, how long, answer or
/// keys and hang up; where the sound is; 回声消除).
class CallsPage extends StatefulWidget {
  const CallsPage({required this.services, super.key});

  final Services services;

  @override
  State<CallsPage> createState() => _CallsPageState();
}

class _CallsPageState extends State<CallsPage> {
  final _number = TextEditingController();

  /// The phone and SIM the person chose to call from; until then [defaultPhoneSim].
  PhoneSim? _route;
  bool _keypad = false;

  Phones get _phones => widget.services.phones;

  /// “这台电脑” or, on a phone or tablet, “这台设备”.
  String get _here => widget.services.capabilities.here;

  /// Compact: 最近通话 on view instead of the dial pad.
  bool _recent = false;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    for (final session in _phones.sessions) {
      unawaited(session.calls.refresh());
    }
    _phones.activity.addListener(_ticking);
    _ticking();
  }

  @override
  void dispose() {
    _phones.activity.removeListener(_ticking);
    _tick?.cancel();
    _number.dispose();
    super.dispose();
  }

  /// Every phone's calls going on, each with its phone.
  List<(PhoneSession, Call)> get _live => [
    for (final session in _phones.sessions)
      for (final call in session.calls.live) (session, call),
  ];

  /// The call's time moves once a second while a call goes on.
  void _ticking() {
    final live = _live.isNotEmpty;
    if (live && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!live) {
      _tick?.cancel();
      _tick = null;
      _keypad = false;
    }
  }

  /// Where a call to the number typed goes out now.
  PhoneSim? get _dialRoute => _route ?? defaultPhoneSim(_phones, PhoneUse.calls, number: _number.text, history: _latestWith);

  /// The phone whose latest call with [number] is the newest.
  PhoneSession? _latestWith(String number) {
    PhoneSession? best;
    DateTime? when;
    for (final session in _phones.sessions) {
      for (final call in session.calls.recents?.calls ?? const <RecentCall>[]) {
        if (call.number.isEmpty || !sameNumber(call.number, number)) continue;
        if (when == null || call.started.isAfter(when)) {
          best = session;
          when = call.started;
        }
      }
    }
    return best;
  }

  void _dial() {
    final n = _number.text.trim();
    final route = _dialRoute;
    if (n.isEmpty || route == null) return;
    unawaited(route.session.calls.dial(n, account: route.sim));
    unawaited(_phones.used(PhoneUse.calls, route.route));
  }

  /// 回拨: on the phone the call was on, its default SIM.
  void _callBack(PhoneSession session, String number) => unawaited(session.calls.dial(number));

  void _type(String key) {
    final text = _number.text;
    final sel = _number.selection;
    final start = sel.isValid ? sel.start : text.length;
    final end = sel.isValid ? sel.end : text.length;
    _number.value = TextEditingValue(
      text: text.replaceRange(start, end, key),
      selection: TextSelection.collapsed(offset: start + key.length),
    );
    setState(() {});
  }

  void _erase() {
    final text = _number.text;
    if (text.isEmpty) return;
    _number.value = TextEditingValue(text: text.substring(0, text.length - 1), selection: TextSelection.collapsed(offset: text.length - 1));
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    final c = RungicTheme.of(context).colors;
    final width = RungicWidth.of(context);
    final compact = width == RungicWidth.compact;
    return ListenableBuilder(
      listenable: Listenable.merge([
        _phones, _phones.activity, s.native.callAudio, s.native.callAudio.debug,
        for (final session in _phones.sessions) ?session.calls.recents,
      ]),
      builder: (context, _) {
        final live = _live;
        final history = _history(canDial: live.isEmpty);
        final side = _side(live);
        final several = _phones.sessions.length > 1;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RPageHeader(
              title: '电话',
              // Compact: one of the two at a time.
              actions: [
                if (compact && live.isEmpty) ...[
                  RPillButton(label: '拨号', compact: true, checked: !_recent, onPressed: () => setState(() => _recent = false)),
                  const SizedBox(width: RungicTokens.spaceS),
                  RPillButton(label: '最近通话', compact: true, checked: _recent, onPressed: () => setState(() => _recent = true)),
                ],
              ],
            ),
            for (final session in _phones.sessions)
              if (session.calls.error case final error?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(RungicTokens.gutter, 0, RungicTokens.gutter, RungicTokens.spaceM),
                  child: RNotice(
                    [
                      if (several) '${_phones.nameOf(session)}：',
                      switch (error.code) {
                        'emergency' => '紧急号码请用手机拨打。',
                        'unavailable' => '手机的通话服务现在不可用：${error.message}',
                        _ => error.message.isEmpty ? '$error' : error.message,
                      },
                    ].join(),
                    tone: RTone.negative,
                  ),
                ),
            if (!(compact && live.isEmpty && !_recent)) PhoneFilters(services: s, use: PhoneUse.calls),
            Expanded(
              child: compact
                  ? KeyedSubtree(
                      key: ValueKey(live.isEmpty && _recent ? 'calls-recent' : 'calls-side'),
                      child: live.isEmpty && _recent ? history : side,
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) => Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: history),
                          Container(width: RungicTokens.hairline, color: c.line),
                          SizedBox(
                            key: const ValueKey('calls-side'),
                            width: RungicWidth.sideWidth(constraints.maxWidth, width),
                            child: side,
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }

  /// The dial pad with 拨打 under it, or the calls going on.
  Widget _side(List<(PhoneSession, Call)> live) => live.isEmpty
      // 拨打 stays in view at the smallest window; the pad and the SIMs scroll.
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(RungicTokens.gutter, RungicTokens.gutter, RungicTokens.gutter, 0),
                child: _dialler(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(RungicTokens.gutter),
              child: _dialButton(),
            ),
          ],
        )
      : SingleChildScrollView(
          padding: const EdgeInsets.all(RungicTokens.gutter),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, (session, call)) in live.indexed) ...[
                if (i > 0) const SizedBox(height: RungicTokens.space3xl),
                _call(session, call),
              ],
            ],
          ),
        );

  Widget _history({required bool canDial}) {
    final t = RungicTheme.of(context);
    final only = _phones.filter(PhoneUse.calls);
    final several = _phones.sessions.length > 1;
    final recent = [
      for (final session in _phones.sessions)
        if (only == null || identical(only, session))
          for (final call in session.calls.recents?.calls ?? const <RecentCall>[]) (session, call),
    ]..sort((a, b) => b.$2.started.compareTo(a.$2.started));
    if (recent.isEmpty) {
      return REmptyState(
        icon: 'phone',
        message: '还没有通话',
        detail: '${widget.services.capabilities.here}连着手机时打进打出的电话会列在这里。手机自己的通话记录还不能同步过来。',
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(RungicTokens.groupMargin, 0, RungicTokens.groupMargin, RungicTokens.space3xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const RSectionLabel('最近通话', inset: RungicTokens.spaceXs),
          RListGroup(children: [
            for (final (session, call) in recent)
              RListRow(
                title: call.number.isEmpty ? '未知号码' : call.number,
                subtitle: several ? '${_summary(call)} · ${_when(call.started)}' : _summary(call),
                value: several ? null : _when(call.started),
                leading: RIcon(
                  call.missed ? 'call-missed' : call.direction == CallDirection.outgoing ? 'call-out' : 'call-in',
                  size: RungicTokens.iconL,
                  color: call.missed ? t.colors.negative : t.colors.dim,
                ),
                onTap: call.number.isEmpty ? null : () => setState(() {
                  _number.text = call.number;
                  _route = phoneSims(_phones, PhoneUse.calls).where((p) => identical(p.session, session)).firstOrNull;
                  _recent = false;
                }),
                trailing: (_) => Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (several) ...[phoneMark(context, _phones, session), const SizedBox(width: RungicTokens.spaceS)],
                    RIconButton(
                      icon: 'phone',
                      label: several ? '用 ${_phones.nameOf(session)} 回拨 ${call.number}' : '回拨 ${call.number}',
                      small: true,
                      onPressed: canDial && call.number.isNotEmpty && phoneOnline(session) ? () => _callBack(session, call.number) : null,
                    ),
                  ],
                ),
              ),
          ]),
          const SizedBox(height: RungicTokens.spaceS),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs),
            child: RNote([
              if (several) '回拨用打进来或打出去的那台手机。',
              '只有$_here连着手机时的通话。手机自己的通话记录还不能同步过来。',
            ].join()),
          ),
        ],
      ),
    );
  }

  static String _summary(RecentCall call) {
    final kind = switch (call.direction) {
      CallDirection.incoming => call.missed ? '未接来电' : '来电',
      CallDirection.outgoing => '去电',
      null => '通话',
    };
    final talked = call.talked;
    if (talked == null) return call.direction == CallDirection.outgoing ? '$kind · 未接通' : kind;
    return '$kind · ${_length(talked)}';
  }

  static String _length(Duration d) {
    if (d.inMinutes == 0) return '${d.inSeconds} 秒';
    final s = d.inSeconds % 60;
    return s == 0 ? '${d.inMinutes} 分' : '${d.inMinutes} 分 $s 秒';
  }

  static String _when(DateTime date) {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    if (date.year == now.year && date.month == now.month && date.day == now.day) return '${two(date.hour)}:${two(date.minute)}';
    final yesterday = now.subtract(const Duration(days: 1));
    if (date.year == yesterday.year && date.month == yesterday.month && date.day == yesterday.day) return '昨天';
    return '${date.month}月${date.day}日';
  }

  Widget _dialler() {
    final empty = _number.text.trim().isEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RField(
          controller: _number,
          label: '号码',
          placeholder: '输入号码',
          large: true,
          keyboardType: TextInputType.phone,
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9*#+ \-]'))],
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _dial(),
          trailing: empty ? null : RIconButton(icon: 'backspace', label: '删除一位', small: true, onPressed: _erase),
        ),
        const SizedBox(height: RungicTokens.spaceXl),
        Center(child: RDialPad(onKey: _type)),
      ],
    );
  }

  Widget _dialButton() {
    final route = _dialRoute;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (phoneSims(_phones, PhoneUse.calls).length > 1) ...[
          PhoneSimRow(
            services: widget.services,
            use: PhoneUse.calls,
            value: route,
            lastUsed: _route == null && route != null && usedLast(_phones, PhoneUse.calls, route) &&
                _latestWith(_number.text) == null,
            onChanged: (p) => setState(() => _route = p),
          ),
          const SizedBox(height: RungicTokens.spaceS),
        ],
        RPrimaryButton(label: '拨打', icon: 'phone', expand: true,
                       onPressed: _number.text.trim().isEmpty || route == null ? null : _dial),
        const SizedBox(height: RungicTokens.spaceS),
        RNote('从手机的号码拨出，接通后声音在$_here上。'),
      ],
    );
  }

  Widget _call(PhoneSession session, Call call) {
    final calls = session.calls;
    final audio = widget.services.native.callAudio;
    final here = calls.audio?.callId == call.id;
    final waiting = calls.waitingForAudio(call.id);
    final moving = calls.movingAudio(call.id);
    final ringing = call.state == CallState.ringing;
    final since = call.since;
    final elapsed = since == null || call.state != CallState.active ? null : DateTime.now().difference(since);
    final direction = switch (call.direction) {
      CallDirection.incoming => '来电',
      CallDirection.outgoing => '去电',
      null => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RCallPanel(
          mode: callMode(call, waiting: waiting),
          title: callNumber(call),
          // Ringing: the state line already says 来电. With several phones, whose call it is.
          detail: switch ([
            if (!ringing && elapsed != null) callClock(elapsed),
            if (!ringing) ?direction,
            if (_phones.sessions.length > 1) _phones.nameOf(session),
          ]) {
            final parts when parts.isEmpty => null,
            final parts => parts.join(' · '),
          },
          label: callStateLabel(call.state),
          controls: ringing
              ? [
                  RCallControl(icon: 'phone', label: '接听', on: true, onTap: () => unawaited(calls.answer(call))),
                  RCallControl(icon: 'hang-up', label: '挂断', danger: true, onTap: () => unawaited(calls.hangUp(call))),
                ]
              : [
                  RCallControl(icon: 'dialpad', label: '按键', on: _keypad, onTap: () => setState(() => _keypad = !_keypad)),
                  RCallControl(icon: 'hang-up', label: '挂断', danger: true, onTap: () => unawaited(calls.hangUp(call))),
                ],
        ),
        if (ringing) ...[
          const SizedBox(height: RungicTokens.spaceXl),
          RNote('在这里接听，声音就在$_here上；也可以直接在手机上接。'),
        ],
        if (!ringing && _keypad) ...[
          const SizedBox(height: RungicTokens.spaceXl),
          Center(child: RDialPad(onKey: (digit) => unawaited(calls.key(call, digit)))),
        ],
        if (!ringing) ...[
          const RSectionLabel('声音', inset: RungicTokens.spaceXs),
          RListGroup(children: [
            RChoiceRow(
              title: '在$_here上',
              subtitle: waiting
                  ? '接通后转到$_here上'
                  : moving
                  ? '正在转到$_here上…'
                  : here
                  ? _microphoneLine(audio.microphone, audio.started)
                  : null,
              checked: here || waiting || moving,
              onTap: () => unawaited(calls.takeOver(call.id)),
            ),
            RChoiceRow(title: '在手机上', checked: !(here || waiting || moving), onTap: () => unawaited(calls.release())),
          ]),
          if (here && audio.microphone) ...[
            const SizedBox(height: RungicTokens.spaceM),
            RListGroup(children: [
              RToggleRow(
                title: '回声消除',
                subtitle: echoCancellationHint(audio.started) ?? '用扬声器时打开，对方就听不到自己的回声',
                value: audio.started['voiceProcessing'] == true,
                onChanged: (on) => unawaited(audio.setVoiceProcessing(on)),
              ),
            ]),
          ],
          if (here && widget.services.capabilities.speakerChoice) ...[
            const SizedBox(height: RungicTokens.spaceM),
            RListGroup(children: [
              RToggleRow(
                title: '扬声器',
                subtitle: '关着时声音在听筒里，贴着耳朵听',
                value: audio.speaker,
                onChanged: (on) => unawaited(audio.setSpeaker(on)),
              ),
            ]),
          ],
          if (here && audio.debug.loop) ...[
            const SizedBox(height: RungicTokens.spaceS),
            const RNote('正在用测试语音代替麦克风（设置 › 调试）', tone: RTone.attention),
          ],
        ],
      ],
    );
  }

  String? _microphoneLine(bool microphone, Map<String, Object?> started) {
    if (microphone) return null;
    return switch (started['reason']) {
      'denied' => '没有麦克风权限：你听得到对方，对方听不到你',
      _ => '$_here没有可用的麦克风：你听得到对方，对方听不到你',
    };
  }
}
