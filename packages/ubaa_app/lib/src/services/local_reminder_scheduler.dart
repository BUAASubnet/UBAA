import 'package:ubaa_app/domain.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeLocalReminderItem, ReminderChannel, ReminderSource;

/// 同渠道本地提醒合并窗口：5 分钟内触发的同渠道事项合并为一条汇总通知防刷屏。
const localReminderCoalesceWindow = Duration(minutes: 5);

/// 本地定时提醒投影与排期窗口（覆盖未来 14 天，滚动裁剪至平台配额上限）。
const localReminderLookaheadDays = 14;

final class _ScheduledCandidate {
  const _ScheduledCandidate({
    required this.item,
    required this.channel,
    required this.eventAt,
    required this.fireAtMs,
    required this.leadMinutes,
    required this.deepLink,
  });

  final BridgeLocalReminderItem item;
  final NotificationChannelId channel;
  final DateTime eventAt;
  final int fireAtMs;
  final int leadMinutes;
  final String deepLink;
}

/// 将 Core 投影的全部 11 类本地提醒条目转换为待排期载荷：
/// 1. 按渠道开关过滤并计算 `fireAtMs = eventAt - leadMinutes`，剔除已过期项；
/// 2. 严格遵守不变量：免打扰时段绝不静音本地定时提醒（`schedule_exam`/`agenda_ddl`）；
/// 3. 同渠道 5 分钟窗口合并防刷屏，并生成不含个人隐私的锁屏脱敏文案；
/// 4. 按触发时间升序滚动裁剪至平台配额上限（iOS: 64 / OHOS: 30 / Android: 64）。
List<LocalReminderPayload> buildLocalReminderPayloads({
  required List<BridgeLocalReminderItem> items,
  required NotificationSettings settings,
  required String accountId,
  required DateTime now,
  required int maxPending,
  int? generation,
}) {
  if (!settings.enabled || maxPending <= 0 || accountId.isEmpty) {
    return const [];
  }
  final nowMs = now.millisecondsSinceEpoch;
  final byChannel = <NotificationChannelId, List<_ScheduledCandidate>>{
    NotificationChannelId.scheduleExam: [],
    NotificationChannelId.agendaDdl: [],
  };

  for (final item in items) {
    final channel = _mapChannel(item.channel);
    if (channel == NotificationChannelId.scheduleExam &&
        !settings.scheduleExamEnabled) {
      continue;
    }
    if (channel == NotificationChannelId.agendaDdl &&
        !settings.agendaDdlEnabled) {
      continue;
    }
    final eventAt = DateTime.tryParse(item.eventAt.rfc3339);
    if (eventAt == null) continue;
    final leadMinutes = channel == NotificationChannelId.scheduleExam
        ? settings.scheduleLeadMinutes
        : settings.ddlLeadMinutes;
    final fireAtMs = eventAt.millisecondsSinceEpoch - leadMinutes * 60 * 1000;
    if (fireAtMs <= nowMs) continue;

    final deepLink = buildReminderDeepLink(
      item: item,
      accountId: accountId,
      eventAt: eventAt,
      generation: generation,
    );
    byChannel[channel]!.add(
      _ScheduledCandidate(
        item: item,
        channel: channel,
        eventAt: eventAt,
        fireAtMs: fireAtMs,
        leadMinutes: leadMinutes,
        deepLink: deepLink,
      ),
    );
  }

  final windowMs = localReminderCoalesceWindow.inMilliseconds;
  final payloads = <LocalReminderPayload>[];

  for (final entry in byChannel.entries) {
    final channel = entry.key;
    final candidates = entry.value;
    if (candidates.isEmpty) continue;
    candidates.sort((a, b) {
      final byTime = a.fireAtMs.compareTo(b.fireAtMs);
      return byTime != 0 ? byTime : a.item.id.compareTo(b.item.id);
    });

    var i = 0;
    while (i < candidates.length) {
      final anchor = candidates[i];
      final group = <_ScheduledCandidate>[anchor];
      var j = i + 1;
      while (j < candidates.length &&
          candidates[j].fireAtMs - anchor.fireAtMs <= windowMs) {
        group.add(candidates[j]);
        j++;
      }
      payloads.add(
        group.length == 1
            ? _singlePayload(anchor)
            : _coalescedPayload(
                channel: channel,
                group: group,
                accountId: accountId,
                generation: generation,
              ),
      );
      i = j;
    }
  }

  payloads.sort((a, b) {
    final byTime = a.fireAtMs.compareTo(b.fireAtMs);
    return byTime != 0 ? byTime : a.id.compareTo(b.id);
  });
  if (payloads.length > maxPending) {
    return List.unmodifiable(payloads.sublist(0, maxPending));
  }
  return List.unmodifiable(payloads);
}

NotificationChannelId _mapChannel(ReminderChannel channel) => switch (channel) {
  ReminderChannel.scheduleExam => NotificationChannelId.scheduleExam,
  ReminderChannel.agendaDdl => NotificationChannelId.agendaDdl,
};

LocalReminderPayload _singlePayload(_ScheduledCandidate candidate) {
  final item = candidate.item;
  final isScheduleExam =
      candidate.channel == NotificationChannelId.scheduleExam;
  final title = item.title.trim().isEmpty
      ? candidate.channel.label
      : item.title.trim();
  final leadHint = _leadHint(item.source, candidate.leadMinutes);
  final location = item.location?.trim();
  final detail = item.body.trim();
  final bodyParts = <String>[
    leadHint,
    if (location != null && location.isNotEmpty) location,
    if (detail.isNotEmpty && detail != location) detail,
  ];
  return LocalReminderPayload(
    id: item.id,
    channel: candidate.channel,
    title: title,
    body: bodyParts.join(' · '),
    redactedTitle: candidate.channel.label,
    redactedBody: isScheduleExam ? '有一项课程或考试即将开始，解锁查看详情' : '有一项日程或待办提醒，解锁查看详情',
    fireAtMs: candidate.fireAtMs,
    deepLink: candidate.deepLink,
  );
}

LocalReminderPayload _coalescedPayload({
  required NotificationChannelId channel,
  required List<_ScheduledCandidate> group,
  required String accountId,
  required int? generation,
}) {
  final first = group.first;
  final isScheduleExam = channel == NotificationChannelId.scheduleExam;
  final titles = [
    for (final c in group)
      c.item.title.trim().isEmpty ? channel.label : c.item.title.trim(),
  ];
  final preview = titles.take(3).join('、');
  final overflow = titles.length > 3 ? ' 等 ${titles.length} 项' : '';
  final title = isScheduleExam
      ? '${group.length} 项即将开始：${titles.first}等'
      : '${group.length} 项待办提醒：${titles.first}等';
  final dateKey = agendaDate(campusDate(first.eventAt));
  final deepLink = isScheduleExam
      ? appLaunchLink(
          accountId,
          'schedule',
          generation: generation,
          date: dateKey,
        )
      : appLaunchLink(
          accountId,
          'agenda',
          generation: generation,
          date: dateKey,
        );
  return LocalReminderPayload(
    id: 'group:${channel.wireName}:${first.fireAtMs}:${first.item.id}',
    channel: channel,
    title: title,
    body: '$preview$overflow',
    redactedTitle: channel.label,
    redactedBody: isScheduleExam
        ? '有 ${group.length} 项课程或考试即将开始，解锁查看详情'
        : '有 ${group.length} 项日程或待办提醒，解锁查看详情',
    fireAtMs: first.fireAtMs,
    deepLink: deepLink,
  );
}

String _leadHint(ReminderSource source, int leadMinutes) => switch (source) {
  ReminderSource.schedule => '$leadMinutes 分钟后上课',
  ReminderSource.exam => '$leadMinutes 分钟后考试',
  ReminderSource.spoc || ReminderSource.judge => '$leadMinutes 分钟后截止',
  ReminderSource.libraryLoans => '$leadMinutes 分钟后应还',
  ReminderSource.libBookBookings => '$leadMinutes 分钟后座位预约生效',
  ReminderSource.beijingCgyy ||
  ReminderSource.hangzhouCgyy => '$leadMinutes 分钟后研讨室预约开始',
  ReminderSource.bykc => '$leadMinutes 分钟后博雅课程开始',
  ReminderSource.ygdk => '阳光打卡提醒',
  ReminderSource.custom => '$leadMinutes 分钟后开始',
};

/// 为全部 11 类本地提醒来源生成统一 `ubaa://open?...` 深链。
String buildReminderDeepLink({
  required BridgeLocalReminderItem item,
  required String accountId,
  required DateTime eventAt,
  int? generation,
}) {
  final nav = item.schoolNavigation;
  final dateKey = agendaDate(campusDate(eventAt));
  return switch (item.source) {
    ReminderSource.schedule =>
      nav != null &&
              nav.term != null &&
              nav.term!.isNotEmpty &&
              nav.week != null &&
              nav.week! >= 1
          ? appLaunchLink(
              accountId,
              'schedule',
              generation: generation,
              scheduleWeek: (term: nav.term!, number: nav.week!),
            )
          : appLaunchLink(
              accountId,
              'schedule',
              generation: generation,
              date: dateKey,
            ),
    ReminderSource.exam => appLaunchLink(
      accountId,
      'feature',
      generation: generation,
      navigation: OpenFeatureRootTarget(
        feature: FeatureId.exam,
        term: nav?.term?.isNotEmpty == true ? nav!.term : null,
      ),
    ),
    ReminderSource.custom => appLaunchLink(
      accountId,
      'agenda',
      generation: generation,
      date: dateKey,
    ),
    ReminderSource.spoc => appLaunchLink(
      accountId,
      'feature',
      generation: generation,
      navigation: nav?.assignmentId != null && nav!.assignmentId!.isNotEmpty
          ? OpenSpocDetailTarget(assignmentId: nav.assignmentId!)
          : const OpenFeatureRootTarget(feature: FeatureId.spoc),
    ),
    ReminderSource.judge => appLaunchLink(
      accountId,
      'feature',
      generation: generation,
      navigation:
          nav?.courseId != null &&
              nav!.courseId!.isNotEmpty &&
              nav.assignmentId != null &&
              nav.assignmentId!.isNotEmpty
          ? OpenJudgeDetailTarget(
              courseId: nav.courseId!,
              assignmentId: nav.assignmentId!,
            )
          : const OpenFeatureRootTarget(feature: FeatureId.judge),
    ),
    ReminderSource.bykc => appLaunchLink(
      accountId,
      'feature',
      generation: generation,
      navigation: OpenBykcCourseTarget(
        courseId: switch (nav?.bykcCourseId?.toInt()) {
          final id? when id > 0 => id,
          _ => null,
        },
      ),
    ),
    ReminderSource.beijingCgyy => appLaunchLink(
      accountId,
      'feature',
      generation: generation,
      navigation: const OpenCgyyOrdersTarget(),
    ),
    ReminderSource.hangzhouCgyy => appLaunchLink(
      accountId,
      'feature',
      generation: generation,
      navigation: const OpenCgyyOrdersTarget(feature: FeatureId.hangzhouCgyy),
    ),
    ReminderSource.libBookBookings => appLaunchLink(
      accountId,
      'feature',
      generation: generation,
      navigation: const OpenLibbookBookingsTarget(),
    ),
    ReminderSource.libraryLoans => appLaunchLink(
      accountId,
      'utility',
      generation: generation,
      utility: AppLaunchUtility.libraryLoans,
    ),
    ReminderSource.ygdk => appLaunchLink(
      accountId,
      'feature',
      generation: generation,
      navigation: const OpenFeatureRootTarget(feature: FeatureId.ygdk),
    ),
  };
}
