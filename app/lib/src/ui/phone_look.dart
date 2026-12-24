// SPDX-License-Identifier: MIT
/// How the pages mark a paired phone (docs/123 “几台手机”): its colour from the theme
/// (RungicColors.phone, by the name Phones keeps), its name, whether it is online, its state in a
/// line; the filters over a list; the choice of “phone · SIM” for a new text or a dialled number.
library;

import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

import '../app/phones.dart';
import '../protocol/connection.dart';
import '../protocol/models.dart';
import '../protocol/phone_link.dart';
import 'app.dart';
import 'sim_choice.dart';

/// [session]'s colour in the look on view.
Color phoneColor(BuildContext context, Phones phones, PhoneSession session) =>
    RungicTheme.of(context).colors.phone(phones.colorOf(session));

bool phoneOnline(PhoneSession session) => session.link.status == LinkStatus.online;

/// The phone mark (dot and name) of [session].
Widget phoneMark(BuildContext context, Phones phones, PhoneSession session, {bool onStrong = false}) => RPhoneMark(
  name: phones.nameOf(session),
  color: phoneColor(context, phones, session),
  online: phoneOnline(session),
  onStrong: onStrong,
);

/// [session]'s dot alone, where its name is already beside it (the sidebar, a row's title).
Widget phoneDot(BuildContext context, Phones phones, PhoneSession session, {double size = RPhoneDot.large}) =>
    RPhoneDot(color: phoneColor(context, phones, session), online: phoneOnline(session), size: size);

/// Since when [session]'s phone is offline, as 10:02 (or 12月22日 10:02 another day).
String? offlineSince(Phones phones, PhoneSession session, {DateTime Function() clock = DateTime.now}) {
  final since = phones.offlineSince(session);
  if (since == null) return null;
  final now = clock();
  String two(int v) => v.toString().padLeft(2, '0');
  final time = '${two(since.hour)}:${two(since.minute)}';
  return since.year == now.year && since.month == now.month && since.day == now.day ? time : '${since.month}月${since.day}日 $time';
}

/// The phone's state in a few words (the sidebar): 局域网 · 76% · Wi-Fi, 离线 · 10:02 起.
String phoneShortLine(Phones phones, PhoneSession session) {
  final link = session.link;
  final device = link.device;
  return switch (link.status) {
    LinkStatus.online => [
      switch (link.endpoint?.route) {
        LinkRoute.mesh => '组网',
        final route => routeLabel(route),
      },
      if (device?.battery case final b?) '$b%',
      if (device?.network case final n?) switch (n) { 'wifi' => 'Wi-Fi', 'cellular' => '移动网络', _ => '没有网络' },
    ].where((part) => part.isNotEmpty).join(' · '),
    LinkStatus.connecting => '正在连接…',
    LinkStatus.offline => switch (offlineSince(phones, session)) { final since? => '离线 · $since 起', null => '离线' },
    LinkStatus.unpaired => '未配对',
  };
}

/// The filters over a list of every phone's texts or calls: 全部, then each phone. Nothing with
/// one phone (there is nothing to narrow).
class PhoneFilters extends StatelessWidget {
  const PhoneFilters({required this.services, required this.use, super.key});

  final Services services;
  final PhoneUse use;

  @override
  Widget build(BuildContext context) {
    final phones = services.phones;
    if (phones.sessions.length < 2) return const SizedBox.shrink();
    final only = phones.filter(use);
    return RFilterBar(children: [
      RFilterPill(
        key: const ValueKey('filter-all'),
        label: '全部',
        checked: only == null,
        onTap: () => phones.setFilter(use, null),
      ),
      for (final session in phones.sessions)
        RFilterPill(
          key: ValueKey('filter-${session.id}'),
          label: phones.nameOf(session),
          color: phoneColor(context, phones, session),
          online: phoneOnline(session),
          checked: identical(only, session),
          onTap: () => phones.setFilter(use, session),
        ),
    ]);
  }
}

/// One way a new text or a dialled number can go out: a phone and one of its SIMs ([sim]: a call
/// account id; null: the phone's default, when it has one SIM or does not say).
class PhoneSim {
  const PhoneSim(this.session, this.sim, this.simLabel);

  final PhoneSession session;
  final String? sim;

  /// The SIM's name; null when the phone does not say.
  final String? simLabel;

  PhoneRoute get route => PhoneRoute(session.id!, sim);

  /// 「G100 · 中国电信」.
  String title(Phones phones) => [phones.nameOf(session), ?simLabel].join(' · ');

  @override
  bool operator ==(Object other) => other is PhoneSim && identical(other.session, session) && other.sim == sim;

  @override
  int get hashCode => Object.hash(identityHashCode(session), sim);
}

/// Every phone's SIMs for [use]: a text's (smsSims) or a call's (the call accounts), one entry
/// per SIM, or one for the phone when it has a single SIM or none listed.
List<PhoneSim> phoneSims(Phones phones, PhoneUse use) => [
  for (final session in phones.sessions)
    ...switch (_sims(session, use)) {
      final sims when sims.length > 1 => [for (final s in sims) PhoneSim(session, s.id, s.label)],
      final sims => [PhoneSim(session, null, sims.firstOrNull?.label ?? _defaultSim(session, use))],
    },
];

List<VoiceAccount> _sims(PhoneSession session, PhoneUse use) => use == PhoneUse.sms
    ? smsSims(session.link.device?.sims ?? const [], session.calls.accounts)
    : session.calls.accounts;

String? _defaultSim(PhoneSession session, PhoneUse use) {
  final sims = session.link.device?.sims ?? const <Sim>[];
  final chosen = sims.where((s) => use == PhoneUse.sms ? s.defaultSms : s.defaultVoice).firstOrNull ?? sims.firstOrNull;
  return chosen == null || chosen.label.isEmpty ? null : chosen.label;
}

/// Where a new text to [number] (or a call to it) goes out first (2026-12-23): the phone
/// that already has [history] with that number, the latest if several do; else the one last used
/// for [use]; else the first online phone. On that phone the SIM last used there, else the
/// phone's default. An offline phone is never the default.
PhoneSim? defaultPhoneSim(Phones phones, PhoneUse use, {String? number, PhoneSession? Function(String number)? history}) {
  final all = phoneSims(phones, use);
  PhoneSim? on(PhoneSession? session, {String? sim}) {
    if (session == null || !phoneOnline(session)) return null;
    final mine = all.where((p) => identical(p.session, session)).toList();
    return mine.where((p) => p.sim == sim).firstOrNull ?? _defaultOf(mine, use) ?? mine.firstOrNull;
  }
  final last = phones.lastUsed(use);
  if (number != null && number.trim().isNotEmpty && history != null) {
    final known = history(number);
    if (known != null) {
      return on(known, sim: last?.phone == known.id ? last?.sim : null) ?? on(phones.byId(last?.phone), sim: last?.sim) ??
          all.where((p) => phoneOnline(p.session)).firstOrNull;
    }
  }
  return on(phones.byId(last?.phone), sim: last?.sim) ?? all.where((p) => phoneOnline(p.session)).firstOrNull;
}

PhoneSim? _defaultOf(List<PhoneSim> sims, PhoneUse use) {
  if (sims.length < 2) return null;
  final listed = sims.first.session.link.device?.sims ?? const <Sim>[];
  final chosen = listed.where((s) => use == PhoneUse.sms ? s.defaultSms : s.defaultVoice).firstOrNull;
  if (chosen == null) return null;
  return sims.where((p) => p.sim == '${chosen.subscription}' || p.simLabel == chosen.label).firstOrNull;
}

/// Whether [p] is where the last text (or call, [use]) went out. A phone remembered without its SIM
/// (phones.json from a version that knew no SIMs here) counts on the SIM it now starts on, [shown].
bool usedLast(Phones phones, PhoneUse use, PhoneSim p, {PhoneSim? shown}) {
  final last = phones.lastUsed(use);
  if (last == null || last.phone != p.session.id) return false;
  return last.sim == null ? shown == null || shown == p : last.sim == p.sim;
}

/// The row that says where it goes out (「从 G100 · 中国电信 发」, 「用 G100 · 中国电信 打」),
/// opening the choice of phone and SIM. [verb]: 发 or 打.
class PhoneSimRow extends StatelessWidget {
  const PhoneSimRow({required this.services, required this.use, required this.value, required this.onChanged,
                     this.lastUsed = false, super.key});

  final Services services;
  final PhoneUse use;
  final PhoneSim? value;
  final ValueChanged<PhoneSim> onChanged;

  /// [value] is the one last used (the row says so).
  final bool lastUsed;

  @override
  Widget build(BuildContext context) {
    final phones = services.phones;
    final current = value;
    final sms = use == PhoneUse.sms;
    final all = phoneSims(phones, use);
    return RListGroup(children: [
      RListRow(
        key: ValueKey('route-${use.name}'),
        title: current == null ? (sms ? '没有在线的手机可以发' : '没有在线的手机可以打') : sms ? '从 ${current.title(phones)} 发' : '用 ${current.title(phones)} 打',
        subtitle: current == null ? null : lastUsed ? '上次用的，点一下换' : all.length > 1 ? '点一下换' : null,
        leading: current == null ? null : phoneDot(context, phones, current.session),
        accessory: all.length > 1 ? RAccessory.chevron : RAccessory.none,
        onTap: all.length < 2 ? null : () => showRChoiceSheet<PhoneSim?>(
          context,
          title: sms ? '从哪台手机发' : '用哪台手机打',
          current: current,
          choices: [
            for (final p in all)
              RChoice<PhoneSim?>(
                p,
                p.title(phones),
                subtitle: !phoneOnline(p.session) ? '离线' : usedLast(phones, use, p, shown: current) ? '上次用的' : null,
                dot: phoneColor(context, phones, p.session),
                online: phoneOnline(p.session),
                enabled: phoneOnline(p.session),
              ),
          ],
          onChosen: (p) {
            if (p != null) onChanged(p);
          },
        ),
      ),
    ]);
  }
}

/// A phone colour's name as 设置 › the phone › 颜色 shows it.
String phoneColorName(String color) => switch (color) {
  'indigo' => '靛蓝',
  'magenta' => '洋红',
  'violet' => '紫',
  'cerulean' => '青蓝',
  'slate' => '石板蓝',
  _ => color,
};
