// SPDX-License-Identifier: MIT
/// What Link shows over other apps (docs/123 “Android：悬浮窗”): a new text as a card, the count
/// left at the screen's edge, a ringing call, the call in progress. Each draws its own shadow
/// inside its [margin], so its window is no larger than what is drawn.
library;

import 'package:flutter/widgets.dart';

import 'buttons.dart';
import 'feedback.dart';
import 'icon.dart';
import 'phone.dart';
import 'pressable.dart';
import 'rungic_theme.dart';

/// The floating card's ground: the page's (light) or a list group's (dark), a hairline, a shadow.
class _FloatGround extends StatelessWidget {
  const _FloatGround({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.dark ? t.colors.fill : t.colors.background,
        borderRadius: BorderRadius.circular(RungicTokens.radiusXl),
        border: Border.all(color: t.colors.line, width: RungicTokens.hairline),
        boxShadow: const [BoxShadow(color: RungicTokens.floatShadow, blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: child,
    );
  }
}

/// A new text: its phone, when, who and the first two lines; a tap opens the conversation, × closes
/// it. With [more] behind it: their number, 全部关掉, and their edges under the card.
class RFloatText extends StatelessWidget {
  const RFloatText({
    required this.from,
    required this.text,
    required this.time,
    required this.onOpen,
    required this.onClose,
    required this.onCloseAll,
    this.phone,
    this.more = 0,
    super.key,
  });

  final String from;
  final String text;
  final String time;

  /// The phone mark; null when the phone is not known.
  final RPhoneMark? phone;
  final int more;
  final VoidCallback onOpen;
  final VoidCallback onClose;
  final VoidCallback onCloseAll;

  /// How far each card behind shows under the one before it.
  static const _peek = 8.0;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final behind = more.clamp(0, 2);
    Widget edge(int depth) => Positioned(
      left: 12.0 * depth,
      right: 12.0 * depth,
      bottom: -_peek * depth - 2,
      child: Container(
        height: 40,
        decoration: BoxDecoration(
          color: t.dark ? c.fill2 : c.side,
          border: Border.all(color: c.line, width: RungicTokens.hairline),
          borderRadius: BorderRadius.circular(RungicTokens.radiusXl),
        ),
      ),
    );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        for (var depth = behind; depth > 0; depth--) edge(depth),
        _FloatGround(
          child: RPressable(
            onTap: onOpen,
            keepPressed: false,
            canRequestFocus: false,
            semanticLabel: '新短信，打开会话',
            builder: (context, _) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 6, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(children: [
                    Expanded(
                      child: Row(children: [
                        RIcon('message', size: RungicTokens.iconS, color: c.dim),
                        const SizedBox(width: 8),
                        if (phone case final phone?) ...[Flexible(child: phone), const SizedBox(width: 8)],
                        Text(time, maxLines: 1, style: t.text(RungicTokens.label, color: c.dim)),
                      ]),
                    ),
                    RIconButton(icon: 'close', label: '关掉', small: true, canRequestFocus: false, onPressed: onClose),
                  ]),
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Text(from, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.text(RungicTokens.title)),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.text(RungicTokens.callout)),
                  ),
                  if (more > 0) ...[
                    const SizedBox(height: 10),
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: Row(children: [
                        Expanded(child: Text('还有 $more 条新短信', maxLines: 1, overflow: TextOverflow.ellipsis,
                                             style: t.text(RungicTokens.label, color: c.dim))),
                        RPillButton(label: '全部关掉', compact: true, onPressed: onCloseAll),
                      ]),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The texts left alone: how many, flat against the screen's edge ([left] or right). A tap shows them.
class RFloatPill extends StatelessWidget {
  const RFloatPill({required this.count, required this.onExpand, this.left = false, super.key});

  final int count;
  final bool left;
  final VoidCallback onExpand;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    const round = Radius.circular(24);
    return RPressable(
      onTap: onExpand,
      keepPressed: false,
      canRequestFocus: false,
      semanticLabel: '$count 条新短信，展开',
      builder: (context, visual) => ExcludeSemantics(
        child: Container(
          padding: left ? const EdgeInsets.fromLTRB(12, 10, 14, 10) : const EdgeInsets.fromLTRB(14, 10, 12, 10),
          decoration: BoxDecoration(
            color: visual == RVisual.hover ? c.strongHover : c.strong,
            borderRadius: left ? const BorderRadius.horizontal(right: round) : const BorderRadius.horizontal(left: round),
            boxShadow: const [BoxShadow(color: RungicTokens.floatShadow, blurRadius: 16, offset: Offset(0, 4))],
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            RIcon('message', size: RungicTokens.iconL, color: c.strongInk),
            const SizedBox(width: 8),
            Text('$count', style: t.text(RungicTokens.title, color: c.strongInk, tabular: true)),
          ]),
        ),
      ),
    );
  }
}

/// A ringing call: 来电, its phone, the number (or name), hang up and answer.
class RFloatRinging extends StatelessWidget {
  const RFloatRinging({required this.name, required this.onHangUp, required this.onAnswer, this.phone, super.key});

  final String name;
  final RPhoneMark? phone;
  final VoidCallback onHangUp;
  final VoidCallback onAnswer;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    return _FloatGround(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
        child: Row(children: [
          Expanded(
            child: MergeSemantics(
              child: Semantics(
                liveRegion: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(children: [
                      Text('来电', style: t.text(RungicTokens.label, color: c.attention, weight: RungicTokens.weightStrong)),
                      if (phone case final phone?) ...[const SizedBox(width: 8), Flexible(child: phone)],
                    ]),
                    Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.text(RungicTokens.title)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          _FloatRound(icon: 'hang-up', label: '挂断', fill: c.negative, onTap: onHangUp),
          const SizedBox(width: 14),
          _FloatRound(icon: 'phone', label: '接听', fill: c.positive, onTap: onAnswer),
        ]),
      ),
    );
  }
}

/// The call in progress: the wave while it is connected, [label] (its time, or what it is doing),
/// hang up. A tap beside the button opens the call's page.
class RFloatCall extends StatelessWidget {
  const RFloatCall({required this.label, required this.active, required this.onOpen, required this.onHangUp, super.key});

  final String label;
  final bool active;
  final VoidCallback onOpen;
  final VoidCallback onHangUp;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    return _FloatGround(
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(
          child: RPressable(
            onTap: onOpen,
            keepPressed: false,
            canRequestFocus: false,
            semanticLabel: '通话，$label，回到通话页',
            builder: (context, _) => ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 13, 4, 13),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  RWave(color: c.positive, active: active, bars: 5, barHeight: 18, spacing: 2),
                  const SizedBox(width: 10),
                  Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.text(RungicTokens.title, tabular: true))),
                ]),
              ),
            ),
          ),
        ),
        // 36 as drawn; the finger has the whole end of the window.
        _FloatRound(icon: 'hang-up', label: '挂断', fill: c.negative, size: RungicTokens.controlS, around: 8, onTap: onHangUp),
      ]),
    );
  }
}

/// A filled round button. [around]: touchable room beyond what is drawn.
class _FloatRound extends StatelessWidget {
  const _FloatRound({required this.icon, required this.label, required this.fill, required this.onTap, this.size = RungicTokens.controlM, this.around = 0});

  final String icon;
  final String label;
  final Color fill;
  final VoidCallback onTap;
  final double size;
  final double around;

  @override
  Widget build(BuildContext context) => RPressable(
    onTap: onTap,
    keepPressed: false,
    canRequestFocus: false,
    semanticLabel: label,
    builder: (context, visual) => Padding(
      padding: EdgeInsets.all(around),
      child: AnimatedScale(
        scale: visual == RVisual.pressed ? RungicTokens.pressScale : 1,
        duration: RungicTokens.quick,
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(shape: BoxShape.circle, color: fill),
          child: RIcon(icon, color: RungicTheme.of(context).colors.negativeInk),
        ),
      ),
    ),
  );
}
