// SPDX-License-Identifier: MIT
/// Link's pieces for several phones in one workspace (docs/123 “几台手机”): the phone's dot, the
/// phone mark (dot and name), the filter pill above a list and the tab of an open remote screen.
/// A phone's colour (RungicColors.phone*) never stands alone: its name is always beside it.
library;

import 'package:flutter/widgets.dart';

import 'rungic_theme.dart';
import 'icon.dart';
import 'pressable.dart';

/// A phone's colour as a dot: filled while the phone is online, a ring of the colour while it is
/// not. On the strong fill (the selected row) a ring of the strong ink goes round it, so the
/// colour still reads there.
class RPhoneDot extends StatelessWidget {
  const RPhoneDot({required this.color, this.online = true, this.onStrong = false, this.size = RungicTokens.dot, super.key});

  final Color color;
  final bool online;
  final bool onStrong;
  final double size;

  /// The sidebar's and the settings' larger dot.
  static const double large = 10;

  /// From the top of a line of body text to a [large] dot centred on it.
  static const bodyInset = (RungicTokens.bodyLine - large) / 2;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: online ? color : null,
        border: online && !onStrong ? null : Border.all(color: onStrong ? c.strongInk : color, width: 1.5),
      ),
    );
  }
}

/// The phone mark: the dot and the phone's name (label, dim), as a conversation, a call or a
/// conversation's header shows whose it is.
class RPhoneMark extends StatelessWidget {
  const RPhoneMark({required this.name, required this.color, this.online = true, this.onStrong = false, super.key});

  final String name;
  final Color color;
  final bool online;
  final bool onStrong;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        RPhoneDot(color: color, online: online, onStrong: onStrong),
        const SizedBox(width: RungicTokens.spaceXs),
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: RungicTokens.markMaxWidth),
            child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: t.text(RungicTokens.label, color: onStrong ? t.colors.strongDim : t.colors.dim)),
          ),
        ),
      ],
    );
  }
}

/// A filter above a list (全部 / G100 / Pixel 9): it only narrows what the list shows, never
/// where anything goes. controlCompact high; the checked one on fill2, with a phone's dot before
/// its name when it stands for a phone.
class RFilterPill extends StatelessWidget {
  const RFilterPill({required this.label, required this.checked, required this.onTap, this.color, this.online = true,
                     this.forced, super.key});

  final String label;
  final bool checked;
  final VoidCallback? onTap;

  /// The phone's colour; null for 全部.
  final Color? color;
  final bool online;
  final RVisual? forced;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final radius = BorderRadius.circular(RungicTokens.controlCompact / 2);
    return RPressable(
      onTap: onTap,
      forced: forced,
      radius: radius,
      semanticLabel: label,
      selected: checked ? true : null,
      mutuallyExclusive: true,
      builder: (context, visual) => AnimatedContainer(
        duration: RungicTokens.quick,
        height: RungicTokens.controlCompact,
        padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceM),
        decoration: BoxDecoration(
          color: switch (visual) {
            RVisual.pressed => c.fill2,
            _ when checked => c.fill2,
            RVisual.hover => c.hover(c.background, c.fill2),
            _ => c.background,
          },
          borderRadius: radius,
          border: Border.all(color: checked ? c.fill2 : c.line, width: RungicTokens.hairline),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (color case final color?) ...[
              RPhoneDot(color: color, online: online),
              const SizedBox(width: RungicTokens.spaceS - RungicTokens.spaceXxs),
            ],
            Text(label, maxLines: 1, style: t.text(RungicTokens.meta, weight: checked ? RungicTokens.weightMedium : null)),
          ],
        ),
      ),
    );
  }
}

/// The filters as one row: 全部 and then one pill per phone, scrolling sideways when they do not
/// fit.
class RFilterBar extends StatelessWidget {
  const RFilterBar({required this.children, super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.fromLTRB(RungicTokens.spaceM, 0, RungicTokens.spaceM, RungicTokens.spaceS),
    child: Row(
      children: [
        for (final (i, child) in children.indexed) ...[
          if (i > 0) const SizedBox(width: RungicTokens.spaceS),
          child,
        ],
      ],
    ),
  );
}

/// The tab of an open remote screen: its phone's dot, “phone · screen” and × (closes it, which
/// disconnects). controlS high; the current one on fill2.
class RDesktopTab extends StatelessWidget {
  const RDesktopTab({required this.label, required this.color, required this.current, required this.onTap,
                     required this.onClose, this.online = true, this.forced, super.key});

  final String label;
  final Color color;
  final bool online;
  final bool current;
  final VoidCallback onTap;
  final VoidCallback onClose;
  final RVisual? forced;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final radius = BorderRadius.circular(RungicTokens.radiusS);
    return RPressable(
      onTap: onTap,
      forced: forced,
      radius: radius,
      semanticLabel: label,
      selected: current ? true : null,
      mutuallyExclusive: true,
      builder: (context, visual) => AnimatedContainer(
        duration: RungicTokens.quick,
        height: RungicTokens.controlS,
        padding: const EdgeInsets.only(left: RungicTokens.spaceM),
        decoration: BoxDecoration(
          color: switch (visual) {
            RVisual.pressed => c.fill2,
            _ when current => c.fill2,
            RVisual.hover => c.hover(c.background, c.fill2),
            _ => c.background,
          },
          borderRadius: radius,
          border: Border.all(color: current ? c.fill2 : c.line, width: RungicTokens.hairline),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            RPhoneDot(color: color, online: online),
            const SizedBox(width: RungicTokens.spaceS),
            Text(label, maxLines: 1, style: t.text(RungicTokens.meta, weight: current ? RungicTokens.weightMedium : null)),
            const SizedBox(width: RungicTokens.spaceXxs),
            _TabClose(label: '关掉 $label', onTap: onClose),
          ],
        ),
      ),
    );
  }
}

/// The tab's ×: its own target, as high as the tab.
class _TabClose extends StatelessWidget {
  const _TabClose({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    final radius = BorderRadius.circular(RungicTokens.radiusS);
    return RPressable(
      onTap: onTap,
      radius: radius,
      semanticLabel: label,
      builder: (context, visual) => Container(
        width: RungicTokens.controlS,
        height: RungicTokens.controlS,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: radius,
          color: visual == RVisual.hover || visual == RVisual.pressed ? c.hover(c.fill2, c.line) : null,
        ),
        child: RIcon('close', size: RungicTokens.iconS, color: c.dim),
      ),
    );
  }
}
