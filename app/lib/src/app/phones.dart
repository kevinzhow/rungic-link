/// The phones paired with this device as one workspace (docs/123 “几台手机”). Every one stays
/// connected at once, each by the route the person chose for it and no other (§2), with its own
/// texts, calls, recent calls and (iOS) push registration. There is no phone “on view”: the pages
/// show every phone together, each conversation, call and screen marked with its phone, and send a
/// reply, a callback or a desktop's input to that phone only.
///
/// phones.json keeps the records in pairing order and, beside them ([PhoneStore.loadMeta],
/// `version` 2), what the workspace remembers: each phone's colour (`colors`), the phone and SIM a
/// new text or a dialled number last went out on (`last`), and the SMS and call lists' filters
/// (`filters`), each its own and kept across a restart. Older files are read as they are, nothing
/// is paired again ([Phones.start]):
/// - a version that knew one phone wrote only `phones`: its phone keeps its recent calls, and the
///   notifications that version posted (with no phone in their buttons) stay that phone's
///   ([unmarked]);
/// - the version with a phone on view wrote `active`: that phone becomes the one last used.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../protocol/connection.dart';
import '../protocol/models.dart';
import '../protocol/pairing.dart';
import '../protocol/phone_link.dart';
import '../protocol/store.dart';
import 'call_center.dart';
import 'push_registration.dart';
import 'sms_center.dart';

/// What the person sees as the phone's name. The gateway sends its configured `name` or else
/// `socket.gethostname()` (gateway/rungic_link/gateway.py:100, in pairing and `hello`); in
/// the phone's Linux container that is a bare hex string such as 875835dc9f84 (seen on the Mac
/// mini 2026-12-22), which means nothing to a person. Such names, and none at all, read 我的手机.
/// The phone's own id is shown only under 设置 › 高级.
String phoneName(String? name) {
  final n = name?.trim() ?? '';
  if (n.isEmpty || n == 'localhost' || RegExp(r'^[0-9a-fA-F]{8,64}$').hasMatch(n)) return '我的手机';
  return n;
}

/// The phones' colours, by the names phones.json keeps (the tokens are RungicColors.phone*), in
/// the order a new phone takes them. None is green, red or amber: those say online, danger and
/// waiting. A colour is only ever shown with the phone's name beside it.
const phoneColors = ['indigo', 'magenta', 'violet', 'cerulean', 'slate'];

/// One paired phone and what this device does with it. The session shown while nothing is paired
/// has a link without a phone (LinkStatus.unpaired).
class PhoneSession {
  PhoneSession({required this.link, required this.sms, required this.calls, this.push});

  final PhoneLink link;
  final SmsCenter sms;
  final CallCenter calls;
  final PushRegistration? push;

  /// What the phone's gateway last listed in `desktop.screens` (docs/123 §5.4): screen id →
  /// Android's state; null until it lists one. Kept while the phone is offline. The 远程桌面 section
  /// asks on each connection; 设置 names the `android` grant by it.
  final screens = ValueNotifier<Map<String, String?>?>(null);

  String? get id => link.phone?.id;

  void dispose() {
    screens.dispose();
    push?.dispose();
    sms.dispose();
    calls.dispose();
    link.dispose();
  }
}

/// The centres for [link] ([phoneId]: its phone; null for the session shown while nothing is paired).
typedef OpenPhone = PhoneSession Function(PhoneLink link, String? phoneId);

/// Which list a filter or a last-used phone is for: texts or calls, each its own.
enum PhoneUse { sms, calls }

/// Where a new text or a dialled number goes out: a phone and, when it has several, its SIM (a
/// call account id; null: the phone's default).
@immutable
class PhoneRoute {
  const PhoneRoute(this.phone, [this.sim]);

  final String phone;
  final String? sim;

  @override
  bool operator ==(Object other) => other is PhoneRoute && other.phone == phone && other.sim == sim;

  @override
  int get hashCode => Object.hash(phone, sim);
}

class Phones extends ChangeNotifier {
  /// [store]: phones.json. [newLink]: a link that keeps its phone's record in the store it is
  /// given. [open]: the centres for a link. [migrated]: once, with the phone of a file written
  /// by a version that knew one phone (its recent calls become this phone's). [removed]: a phone
  /// was removed here (its recent calls go with it).
  Phones({
    required PhoneStore store,
    required this._newLink,
    required this._open,
    this._migrated,
    this._removed,
  }) : _book = _Book(store);

  /// Tests and renders: these sessions, nothing stored. With none paired the one given is the
  /// session shown while nothing is paired. [colors]: phone id → colour, else in order.
  Phones.fixed(List<PhoneSession> sessions, {Map<String, String> colors = const {}, PhoneRoute? lastSms, PhoneRoute? lastCall})
    : _book = null,
      _newLink = null,
      _open = null,
      _migrated = null,
      _removed = null {
    _meta.colors.addAll(colors);
    if (lastSms != null) _meta.last[PhoneUse.sms] = lastSms;
    if (lastCall != null) _meta.last[PhoneUse.calls] = lastCall;
    for (final session in sessions) {
      _watch(session);
      if (session.link.phone != null) _sessions.add(session);
    }
    _idle = sessions.where((s) => s.link.phone == null).firstOrNull;
    _colourEveryPhone();
  }

  final _Book? _book;
  final PhoneLink Function(PhoneStore slot)? _newLink;
  final OpenPhone? _open;
  final void Function(String phoneId)? _migrated;
  final void Function(String phoneId)? _removed;

  final _sessions = <PhoneSession>[];
  late final _Meta _meta = _book?.meta ?? _Meta();

  /// The session without a phone, for pairing while none is paired.
  PhoneSession? _idle;
  bool _pairing = false;
  bool _disposed = false;

  /// Any phone's link, texts or calls changed (the sidebar, the call bar, the background care).
  final activity = _Activity();

  /// The paired phones, in pairing order.
  List<PhoneSession> get sessions => List.unmodifiable(_sessions);

  /// While nothing is paired: the session the pair page pairs.
  PhoneSession get idle => _idle ?? _sessions.first;

  bool get paired => _sessions.isNotEmpty;

  /// A pairing is under way here (the pair page, from connecting until it ends). Android keeps its
  /// foreground service for it: Android 15+ cuts a background app without one off the network and
  /// destroys its sockets, which ended pairings whose person switched apps to read the digits.
  bool get pairing => _pairing;
  set pairing(bool on) {
    if (_pairing == on) return;
    _pairing = on;
    _changed();
  }

  /// Some phone is online.
  bool get anyOnline => _sessions.any((s) => s.link.status == LinkStatus.online);

  PhoneSession? byId(String? id) => id == null ? null : _sessions.where((s) => s.id == id).firstOrNull;

  /// Whose call the call bar shows: a phone with a call ringing, else the first with a call going
  /// on. Every phone's calls ring here; answering goes to the phone the call is on.
  PhoneSession? get callSession =>
      _sessions.where((s) => s.calls.live.any((c) => c.state == CallState.ringing)).firstOrNull ??
      _sessions.where((s) => s.calls.live.isNotEmpty).firstOrNull;

  /// The phone's name as the pages show it: two phones by one name are told apart by where each
  /// is reached, on one host by the port too.
  String nameOf(PhoneSession session) {
    final name = phoneName(session.link.phone?.name);
    final same = _sessions.where((s) => phoneName(s.link.phone?.name) == name);
    if (same.length < 2) return name;
    final phone = session.link.phone;
    final address = phone?.addresses.firstOrNull;
    if (phone == null || address == null) return name;
    final together = same.where((s) => s.link.phone?.addresses.firstOrNull?.host == address.host).length > 1;
    return '$name（${together ? Endpoint(address.host, address.port ?? phone.portOrDefault) : address.host}）';
  }

  /// [link]'s phone's name for notifications while several phones are paired (null with one: the
  /// notifications read as they always did).
  String? labelFor(PhoneLink link) {
    if (_sessions.length < 2 || link.phone == null) return null;
    final session = _sessions.where((s) => identical(s.link, link)).firstOrNull;
    return session == null ? phoneName(link.phone!.name) : nameOf(session);
  }

  /// [session]'s colour, a name from [phoneColors].
  String colorOf(PhoneSession session) => _meta.colors[session.id] ?? phoneColors.first;

  /// The person chose [color] for [session]'s phone (设置 › the phone › 颜色).
  Future<void> setColor(PhoneSession session, String color) async {
    final id = session.id;
    if (id == null || !phoneColors.contains(color) || _meta.colors[id] == color) return;
    _meta.colors[id] = color;
    _changed();
    await _book?.write();
  }

  /// Where the last new text ([PhoneUse.sms]) or dialled number ([PhoneUse.calls]) went out,
  /// while that phone is still paired.
  PhoneRoute? lastUsed(PhoneUse use) {
    final last = _meta.last[use];
    return last == null || byId(last.phone) == null ? null : last;
  }

  /// A text or a call went out by [route]: the next one starts there.
  Future<void> used(PhoneUse use, PhoneRoute route) async {
    if (_meta.last[use] == route) return;
    _meta.last[use] = route;
    _changed();
    await _book?.write();
  }

  /// The list's filter: the phone it shows alone, or null for 全部. A phone removed since reads
  /// as 全部.
  PhoneSession? filter(PhoneUse use) => byId(_meta.filters[use]);

  Future<void> setFilter(PhoneUse use, PhoneSession? only) async {
    final id = only?.id;
    if (_meta.filters[use] == id) return;
    if (id == null) {
      _meta.filters.remove(use);
    } else {
      _meta.filters[use] = id;
    }
    _changed();
    await _book?.write();
  }

  /// What [link] does with a notification's button that names no phone. Only a version that knew
  /// one phone posted such buttons, and phones.json written by that version says which phone it
  /// was (recorded at migration, `legacy`). That phone takes them while it is paired; when it is
  /// not, or the file never said (one written by a later version), no phone is guessed: the first
  /// phone answers that the text was not sent, and nothing goes out.
  Unmarked unmarked(PhoneLink link) {
    final legacy = _meta.legacy;
    final owner = _sessions.where((s) => legacy != null && s.id == legacy).firstOrNull;
    if (owner != null) return identical(owner.link, link) ? Unmarked.take : Unmarked.ignore;
    return identical(_sessions.firstOrNull?.link, link) ? Unmarked.refuse : Unmarked.ignore;
  }

  /// A phone whose text's notification was tapped (SmsCenter.opening): the shell goes to 短信,
  /// the SMS page opens that conversation.
  PhoneSession? get opening => _sessions.where((s) => s.sms.opening != null).firstOrNull;

  /// Loads phones.json and connects every phone in it, each by its own route.
  Future<void> start() async {
    final book = _book!;
    final records = await book.store.load();
    final stored = await book.store.loadMeta();
    book.records.addAll(records);
    final fresh = stored['version'] == null;
    if (!fresh) {
      _meta.read(stored);
    } else if (stored['active'] case final String active) {
      // The version with a phone on view: that phone is where the next text and call go.
      _meta.last[PhoneUse.sms] = PhoneRoute(active);
      _meta.last[PhoneUse.calls] = PhoneRoute(active);
    } else if (records.isNotEmpty) {
      // A version that knew one phone: that phone, as it was (its address, its grants, its recent
      // calls, its notifications); nothing is paired again. Before its centres read their files.
      _meta.legacy = records.first.id;
      _migrated?.call(records.first.id);
    }
    for (final record in records) {
      _sessions.add(await _start(record.id));
    }
    if (_sessions.isEmpty) _idle = await _start(null);
    _colourEveryPhone();
    if (fresh && records.isNotEmpty) await book.write();
    _changed();
  }

  /// Each phone without a colour takes the first one no other phone has (in pairing order).
  bool _colourEveryPhone() {
    var changed = false;
    for (final session in _sessions) {
      final id = session.id;
      if (id == null || _meta.colors.containsKey(id)) continue;
      final taken = {for (final s in _sessions) ?_meta.colors[s.id]};
      _meta.colors[id] = phoneColors.where((c) => !taken.contains(c)).firstOrNull ??
          phoneColors[_sessions.indexOf(session) % phoneColors.length];
      changed = true;
    }
    return changed;
  }

  /// A phone just paired (the pair page): a phone already here is paired again in place, a new one
  /// joins the others with a colour of its own.
  Future<void> adopt(Paired paired) async {
    final known = byId(paired.phoneId);
    if (known != null) {
      await known.link.adopt(paired);
      _changed();
      return;
    }
    final book = _book;
    if (book == null) {
      final idle = this.idle;
      await idle.link.adopt(paired);
      if (!_sessions.contains(idle)) _sessions.add(idle);
      _colourEveryPhone();
      _changed();
      return;
    }
    final session = _open!(_newLink!(_Slot(book, null)), paired.phoneId);
    _watch(session);
    await session.link.start();
    await session.link.adopt(paired);
    _sessions.add(session);
    _colourEveryPhone();
    await book.write();
    final empty = _idle;
    _idle = null;
    _changed();
    empty?.dispose();
  }

  /// Removes [session]'s phone here and tells it to forget this device if it is online (§4); the
  /// other phones stay. Its colour, filters and last use go with it.
  Future<void> forget(PhoneSession session) async {
    final id = session.id;
    await session.link.forget();
    _sessions.remove(session);
    _meta.forget(id);
    final book = _book;
    if (book != null) {
      await book.write();
      if (_sessions.isEmpty) _idle = await _start(null);
    } else if (_sessions.isEmpty) {
      _idle = session;
    }
    _changed();
    if (id != null) _removed?.call(id);
    if (!identical(session, _idle)) session.dispose();
  }

  Future<PhoneSession> _start(String? id) async {
    final session = _open!(_newLink!(_Slot(_book!, id)), id);
    _watch(session);
    await session.link.start();
    return session;
  }

  /// The person came back to the app: phones not connected are tried now, not at the next retry, and
  /// the others are asked for their texts and calls again.
  void catchUp() {
    for (final session in _sessions) {
      session.link.connectNow();
      if (!session.link.reachable) continue;
      unawaited(session.sms.refresh());
      unawaited(session.calls.refresh());
    }
  }

  /// When [session]'s phone went offline, while it is (the sidebar: 离线 · 10:02 起).
  DateTime? offlineSince(PhoneSession session) => _offline[session];
  final _offline = <PhoneSession, DateTime>{};

  void _watch(PhoneSession session) {
    void seen() {
      if (session.link.status == LinkStatus.offline) {
        _offline.putIfAbsent(session, DateTime.now);
      } else {
        _offline.remove(session);
      }
    }
    seen();
    session.link.addListener(seen);
    session.link.addListener(activity._ping);
    session.calls.addListener(activity._ping);
    session.sms.addListener(activity._ping);
    session.screens.addListener(activity._ping);
    session.sms.addListener(() {
      if (session.sms.opening != null) _changed();
    });
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final session in {..._sessions, ?_idle}) {
      session.dispose();
    }
    activity.dispose();
    super.dispose();
  }
}

class _Activity extends ChangeNotifier {
  void _ping() => notifyListeners();
}

/// What phones.json keeps beside the records (`version` 2).
class _Meta {
  final colors = <String, String>{};
  final last = <PhoneUse, PhoneRoute>{};
  final filters = <PhoneUse, String>{};

  /// The phone of a file a version that knew one phone wrote ([Phones.unmarked]).
  String? legacy;

  void read(Map<String, Object?> json) {
    for (final MapEntry(:key, :value) in (json['colors'] as Map? ?? const {}).entries) {
      if (key is String && value is String && phoneColors.contains(value)) colors[key] = value;
    }
    for (final use in PhoneUse.values) {
      if ((json['last'] as Map?)?[use.name] case {'phone': final String phone} && final route) {
        last[use] = PhoneRoute(phone, route['sim'] as String?);
      }
      if ((json['filters'] as Map?)?[use.name] case final String phone) filters[use] = phone;
    }
    legacy = json['legacy'] as String?;
  }

  Map<String, Object?> toJson() => {
    'version': 2,
    'colors': colors,
    'last': {for (final MapEntry(:key, :value) in last.entries) key.name: {'phone': value.phone, 'sim': ?value.sim}},
    'filters': {for (final MapEntry(:key, :value) in filters.entries) key.name: value},
    'legacy': ?legacy,
  };

  void forget(String? id) {
    if (id == null) return;
    colors.remove(id);
    last.removeWhere((_, route) => route.phone == id);
    filters.removeWhere((_, phone) => phone == id);
    if (legacy == id) legacy = null;
  }
}

/// phones.json as every link shares it: the records in pairing order and the workspace's
/// [meta], written one write after another.
class _Book {
  _Book(this.store);

  final PhoneStore store;
  final records = <PhoneRecord>[];
  final meta = _Meta();
  Future<void> _writing = Future.value();

  Future<void> write() {
    final phones = [...records];
    final kept = meta.toJson();
    return _writing = _writing.then((_) => store.save(phones, meta: kept));
  }
}

/// One link's view of phones.json: its own record. A link adopting a phone adds it; one forgetting
/// its phone removes it.
class _Slot extends PhoneStore {
  _Slot(this.book, this.id) : super(book.store.file);

  final _Book book;
  String? id;

  @override
  Future<List<PhoneRecord>> load() async => [...book.records.where((r) => r.id == id)];

  @override
  Future<Map<String, Object?>> loadMeta() async => book.meta.toJson();

  @override
  Future<void> save(List<PhoneRecord> phones, {Map<String, Object?> meta = const {}}) {
    final record = phones.firstOrNull;
    final at = id == null ? -1 : book.records.indexWhere((r) => r.id == id);
    if (record == null) {
      if (at >= 0) book.records.removeAt(at);
    } else if (at >= 0) {
      book.records[at] = record;
    } else {
      book.records.add(record);
    }
    id = record?.id;
    return book.write();
  }
}
