// SPDX-License-Identifier: MIT
import 'package:flutter/foundation.dart';

import '../platform/native.dart';
import 'phones.dart';

/// Tells the floating window (Android, LinkCapabilities.floatingWindow; docs/123 “Android：悬浮窗”)
/// which phones are paired, with the names and colours the pages show them by: its cards say whose
/// a text or a call is. Everything else reaches the window with the notifications.
class FloatingWindow {
  FloatingWindow(this.native, this.phones) {
    phones.addListener(_tell);
    phones.activity.addListener(_tell);      // a phone's name comes with its link
    _tell();
  }

  final NativeBridge native;
  final Phones phones;
  List<Map<String, String>>? _told;

  void _tell() {
    final now = [
      for (final session in phones.sessions)
        {'id': session.id ?? '', 'name': phones.nameOf(session), 'color': phones.colorOf(session)},
    ];
    if (_told != null && _told!.length == now.length && Iterable.generate(now.length).every((i) => mapEquals(_told![i], now[i]))) return;
    _told = now;
    native.floatingPhones(now);
  }

  void dispose() {
    phones.removeListener(_tell);
    phones.activity.removeListener(_tell);
  }
}
