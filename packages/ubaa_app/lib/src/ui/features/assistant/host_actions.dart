import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../shared/dialogs/date_range.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/dialogs/sheet.dart';
import '../course_hub/navigation.dart' show CourseHubPage;
import '../spoc_classroom/classroom_format.dart';
import '../spoc_classroom/player_page.dart';

import 'assistant_shell.dart';

/// 真实节次、日期范围与本地保存位置均不交给模型。只有缺少选择条件才询问。
class AssistantActions implements AssistantHostActions {
  AssistantActions(
    this.context,
    this.generation,
    this.shell,
    this.current,
    this.active, {
    required this.navigate,
    required this.localPage,
    this.onInteraction,
  });
  final ValueChanged<AssistantLink> navigate;
  final VoidCallback? Function(String) localPage;
  final VoidCallback? onInteraction;

  @override
  Future<AssistantAction?> openPage(String page) async {
    if (!await current()) return null;
    final local = localPage(page);
    final link = page == 'course' ? await _course() : shell.destination(page);
    if (local == null && link == null) {
      return const {'project', 'feedback', 'userGroup'}.contains(page)
          ? _checked(shell.systemEffect(page))
          : null;
    }
    final title =
        link?.label ??
        const {
          'models': '模型服务',
          'policy': '隐私政策',
          'history': '历史对话',
          'memories': '个人记忆',
        }[page];
    return AssistantAction('本轮结束后打开「$title」。', () async {
      if (!await current()) return null;
      if (local != null) {
        local();
      } else {
        navigate(link!);
      }
      return '已安排打开页面';
    });
  }

  @override
  Future<AssistantAction?> updateSetting(String setting, String value) async =>
      await current() ? _checked(shell.setting(setting, value)) : null;

  AssistantAction? _checked(AssistantAction? action) {
    if (action == null) return null;
    return AssistantAction(action.impact, () async {
      if (!await current()) return null;
      return action.run();
    });
  }

  final BuildContext context;
  final ValueNotifier<int> generation;
  final AssistantShell shell;
  final Future<bool> Function() current;
  final bool Function() active;

  Future<T?> _choose<T extends Object>(
    String title,
    List<T> items,
    String Function(T) label,
  ) async {
    if (items.isEmpty) return null;
    if (items.length == 1) return items.single;
    if (!await current() || !context.mounted) return null;
    onInteraction?.call();
    final answer = await showUiSheet<T>(
      context,
      builder: (context) => UiScopeBoundary(
        generation: generation,
        child: UiSheetBody(
          title: title,
          children: [
            for (var index = 0; index < items.length; index++) ...[
              if (index > 0) const Divider(height: 1),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(label(items[index])),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(context, items[index]),
              ),
            ],
          ],
        ),
      ),
    );
    if (answer == null) throw AssistantCancelled();
    return answer;
  }

  Future<AssistantLink?> _course() async {
    final pages = shell.pages, source = shell.pages?.courseHub;
    if (pages == null || source == null) return null;
    if (source.value.courses.isEmpty) {
      await pages.onRefreshCourseHub?.call();
      if (!await current()) return null;
    }
    final snapshot = source.value;
    final courses = snapshot.courses
        .where((item) => item.key.isNotEmpty)
        .toList();
    final course = await _choose(
      '选择课程主页',
      courses,
      (c) => [c.name, ...c.teachers, ?c.courseCode].join(' · '),
    );
    if (course == null || !await current()) return null;
    return (
      label: '${course.name} · 课程主页',
      icon: Icons.school_outlined,
      open: () {
        final now = source.value;
        if (shell.current() &&
            snapshot.termCode == now.termCode &&
            now.courses.any(
              (c) => c.key == course.key && c.name == course.name,
            )) {
          shell.openCourseHub(CourseHubPage.course, course.key);
        }
      },
    );
  }

  @override
  Future<AssistantAction?> openLiveOrReplay(
    String name,
    String? session, {
    required bool replay,
  }) async {
    final access = shell.classroomAccess;
    if (access == null) return null;
    final courses = await access.courses();
    if (!await current()) return null;
    final options = courses.data
        .where(
          (c) =>
              c.courseId.isNotEmpty &&
              c.name.toLowerCase().contains(name.toLowerCase()),
        )
        .toList();
    final course = await _choose(
      '选择课程',
      options,
      (c) => [c.name, ?c.teacher].join(' · '),
    );
    if (course == null || !await current()) return null;
    final catalog = await access.service.catalog(course.courseId);
    if (!await current() || catalog.data.courseId.isEmpty) return null;
    final status = replay ? ClassroomStatus.replay : ClassroomStatus.live;
    String label(ClassroomSessionSummary s) => [
      s.title,
      if (s.week != null) '第${s.week}周',
      sessionStart(s).toString().split(' ').first,
      sessionTimeRange(s),
      s.lecturer,
    ].join(' · ');
    final periods = catalog.data.sessions
        .where(
          (s) =>
              s.status == status &&
              s.subId.isNotEmpty &&
              label(s).toLowerCase().contains(session?.toLowerCase() ?? ''),
        )
        .toList();
    final item = await _choose('选择节次', periods, label);
    if (item == null || !await current()) return null;
    return AssistantAction(
      '将打开${course.name}的播放器：${label(item)}。不会下载或上传媒体。',
      () async {
        final fresh = await access.service.catalog(course.courseId);
        if (!await current() ||
            catalog.resolvedRoute == null ||
            fresh.resolvedRoute != catalog.resolvedRoute ||
            fresh.data.courseId != catalog.data.courseId) {
          return null;
        }
        final actual = fresh.data.sessions
            .where(
              (s) =>
                  s.subId == item.subId &&
                  s.status == status &&
                  label(s) == label(item),
            )
            .singleOrNull;
        if (actual == null || !context.mounted) return null;
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => UiScopeBoundary(
              generation: generation,
              child: ClassroomPlayerPage(
                access: access,
                courseId: fresh.data.courseId,
                courseTitle: fresh.data.title,
                session: actual,
              ),
            ),
          ),
        );
        return '已返回助手，播放状态以课堂页面为准。';
      },
    );
  }

  @override
  Future<AssistantAction?> exportIcs(
    String? startDate,
    String? through,
    bool? includeCompleted,
  ) async {
    final access = shell.agendaAccess;
    final live = access.liveState?.value;
    final service = live == null ? access.service : live.service;
    final save = access.saveFile;
    final term = live?.term ?? access.term;
    if (service == null || save == null || !active()) return null;
    final start = homeParseDate(startDate ?? ''),
        last = homeParseDate(through ?? '');
    if ((startDate != null || through != null) &&
        (start == null ||
            last == null ||
            start.isAfter(last) ||
            start.year < 2000 ||
            last.isAfter(DateTime(2100)))) {
      return null;
    }
    if (start == null || last == null) onInteraction?.call();
    final dates = start != null && last != null
        ? DateTimeRange(start: start, end: last)
        : await uiShowDateRangePicker(
            context,
            firstDate: DateTime(2000),
            lastDate: DateTime(2100),
            helpText: '选择日历导出日期范围',
            builder: (_, child) =>
                UiScopeBoundary(generation: generation, child: child!),
          );
    if (dates == null) throw AssistantCancelled();
    if (!await current()) return null;
    final include =
        includeCompleted ??
        await _choose('导出内容', [false, true], (v) => v ? '包含已完成事项' : '仅未完成事项');
    if (include == null || !await current()) return null;
    final from = agendaDate(dates.start), end = agendaDate(dates.end);
    bool usable() => active() && access.liveState?.value == live;
    return AssistantAction(
      '将把 $from 至 $end 的${include ? "可见事项（含已完成）" : "未完成事项"}导出为未加密的 ICS。由你选择保存位置，不开启同步。${term.trim().isEmpty ? '尚无学期信息，仅导出自建日程。' : ''}',
      () async {
        if (!usable()) return null;
        final result = await service.exportIcs(
          AgendaQuery(
            route: ConnectionMode.direct,
            term: term,
            from: from,
            to: agendaDate(
              DateTime(dates.end.year, dates.end.month, dates.end.day + 1),
            ),
            now: agendaTime(campusDate(clock.now())),
            includeHidden: false,
            ygdkEnabled: false,
            ygdkWeekDone: false,
            ygdkTermDone: false,
          ),
          includeCompleted: include,
        );
        if (!await current() || !usable()) return null;
        onInteraction?.call();
        final saved = await save(result, 'UBAA-$from-$end.ics', usable);
        if (!usable()) return null;
        return switch (saved) {
          AgendaFileResult.saved =>
            '已导出 ${result.exportedCount} 项，跳过 ${result.skippedUnknownTimeCount} 项时间未定事项。',
          AgendaFileResult.cancelled => throw AssistantCancelled(),
          AgendaFileResult.superseded ||
          AgendaFileResult.savedBeforeScopeChange => null,
        };
      },
    );
  }
}
