// SPDX-License-Identifier: MIT
/// What the floating window over other apps draws (docs/123 “Android：悬浮窗”). The native half
/// (android/…/LinkOverlay.kt) decides what is shown and owns the window; each window has a light
/// Flutter engine of its own running [FloatWindow], which gets the content on `rungic_link/float`
/// (`show`), says how large it is (`size`) and when it is on view (`drawn`), and sends the presses
/// back (`press`). When the window goes (`show` with nothing) it forgets the content; it knows no phone.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

import '../app/sms_text.dart';
import '../protocol/models.dart';
import 'calls_page.dart';

/// The window's side of its channel.
const floatChannel = MethodChannel('rungic_link/float');

class FloatWindow extends StatefulWidget {
  const FloatWindow({this.clock = DateTime.now, super.key});

  /// Now (tests and renders pin it).
  final DateTime Function() clock;

  @override
  State<FloatWindow> createState() => _FloatWindowState();
}

class _FloatWindowState extends State<FloatWindow> {
  final _box = GlobalKey();
  Map<String, Object?>? _content;
  Timer? _second;

  /// The last size and content told.
  (Size, bool, Object?)? _told;

  @override
  void initState() {
    super.initState();
    floatChannel.setMethodCallHandler((call) async {
      if (call.method == 'show') _show(call.arguments as Map?);
    });
    unawaited(floatChannel.invokeMethod<Map<Object?, Object?>>('ready').then(_show));
  }

  @override
  void dispose() {
    _second?.cancel();
    super.dispose();
  }

  /// Null: the window is gone; its content goes too, and this waits for the next one.
  void _show(Map<Object?, Object?>? content) {
    if (!mounted) return;
    setState(() => _content = content?.cast<String, Object?>());
    _told = null;          // said again for each content: the window may have been out of sight meanwhile
    // The call's time goes on.
    final ticking = _content?['kind'] == 'call' && _content?['since'] != null;
    if (!ticking) _second?.cancel();
    if (ticking && !(_second?.isActive ?? false)) {
      _second = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    }
  }

  void _press(String what) => unawaited(floatChannel.invokeMethod<void>('press', {'what': what, 'id': _content?['id']}));

  /// After a frame: the window takes the content's size, and is let into sight once it has it.
  void _measure() {
    final box = _box.currentContext?.findRenderObject() as RenderBox?;
    if (!mounted || box == null || !box.hasSize) return;
    final view = View.of(context);
    final size = Size((box.size.width * view.devicePixelRatio).ceilToDouble(), (box.size.height * view.devicePixelRatio).ceilToDouble());
    final fits = view.physicalSize == size;
    final kind = _content?['kind'];
    if (_told == (size, fits, kind)) return;
    _told = (size, fits, kind);
    final say = {'width': size.width.toInt(), 'height': size.height.toInt(), 'kind': kind};
    if (!fits) {
      unawaited(floatChannel.invokeMethod<void>('size', say));
      return;
    }
    // One frame later: by then every frame of the size before has left the raster thread, however
    // busy the phone is, and the window never comes into sight with one of those stretched in it.
    final told = _told;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted && told == _told) unawaited(floatChannel.invokeMethod<void>('drawn', say));
      })
      ..scheduleFrame();
  }

  @override
  Widget build(BuildContext context) {
    final content = _content;
    if (content == null) return const SizedBox.shrink();
    MediaQuery.sizeOf(context);          // measured again when the window has changed
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    final widest = (content['maxWidth'] as num?)?.toDouble() ?? MediaQuery.sizeOf(context).width;
    return RungicTheme(
      tokens: MediaQuery.platformBrightnessOf(context) == Brightness.dark ? RungicTokens.darkTokens : RungicTokens.lightTokens,
      // No app above it that would give a direction.
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: 0,
          minHeight: 0,
          maxWidth: widest,
          maxHeight: double.infinity,
          child: KeyedSubtree(key: _box, child: _of(content, widest)),
        ),
      ),
    );
  }

  Widget _of(Map<String, Object?> content, double widest) {
    final left = content['side'] == 'left';
    return switch (content['kind']) {
      'text' => _card(widest, RFloatText(
        from: formatPhone(content['from'] as String? ?? ''),
        text: content['body'] as String? ?? '',
        time: _when(content['at'] as int?),
        phone: _phone(content),
        more: content['more'] as int? ?? 0,
        onOpen: () => _press('open'),
        onClose: () => _press('close'),
        onCloseAll: () => _press('closeAll'),
      )),
      'pill' => Padding(
        padding: left
            ? const EdgeInsets.fromLTRB(0, RungicTokens.spaceM, RungicTokens.spaceXl, RungicTokens.spaceXl)
            : const EdgeInsets.fromLTRB(RungicTokens.spaceXl, RungicTokens.spaceM, 0, RungicTokens.spaceXl),
        child: RFloatPill(count: content['count'] as int? ?? 0, left: left, onExpand: () => _press('expand')),
      ),
      'ringing' => _card(widest, RFloatRinging(
        name: formatPhone(content['name'] as String? ?? ''),
        phone: _phone(content),
        onHangUp: () => _press('refuse'),
        onAnswer: () => _press('answer'),
      )),
      'call' => Padding(
        padding: left
            ? const EdgeInsets.fromLTRB(RungicTokens.spaceM, RungicTokens.spaceM, RungicTokens.spaceXxl, RungicTokens.space3xl)
            : const EdgeInsets.fromLTRB(RungicTokens.spaceXxl, RungicTokens.spaceM, RungicTokens.spaceM, RungicTokens.space3xl),
        child: RFloatCall(
          label: _callLabel(content),
          active: content['state'] == CallState.active.name,
          onOpen: () => _press('openCall'),
          onHangUp: () => _press('hangUp'),
        ),
      ),
      _ => const SizedBox.shrink(),
    };
  }

  /// A card as wide as the screen less its margins, no wider than a form; the shadow lies in the margins.
  Widget _card(double widest, Widget card) {
    final side = widest > RungicTokens.formWidth + 2 * RungicTokens.space3xl ? RungicTokens.space3xl : RungicTokens.spaceM;
    final width = (widest - 2 * side).clamp(0.0, RungicTokens.formWidth);
    return Padding(
      padding: EdgeInsets.fromLTRB(side, RungicTokens.spaceS, side, RungicTokens.space3xl),
      child: SizedBox(width: width, child: card),
    );
  }

  RPhoneMark? _phone(Map<String, Object?> content) => switch (content['phone']) {
    final String name => RPhoneMark(name: name, color: (MediaQuery.platformBrightnessOf(context) == Brightness.dark ? rungicDark : rungicLight)
        .phone(content['color'] as String? ?? '')),
    _ => null,
  };

  String _when(int? at) {
    if (at == null) return '';
    final now = widget.clock();
    final date = DateTime.fromMillisecondsSinceEpoch(at);
    return now.difference(date) < const Duration(minutes: 1) ? '刚刚' : smsWhen(date, now);
  }

  /// The time since it connected; until then what it is doing.
  String _callLabel(Map<String, Object?> content) {
    if (content['since'] case final int since) return callClock(widget.clock().difference(DateTime.fromMillisecondsSinceEpoch(since)));
    return switch (CallState.values.asNameMap()[content['state']]) {
      null || CallState.ringing => '正在接通…',
      final state => callStateLabel(state),
    };
  }
}
