part of '../assistant_records.dart';

extension _Academic on _Read {
  String? _selectTerm(List<(String, String)> terms) {
    final match = terms
        .where((t) => t.$1 == selection.term || t.$2 == selection.term)
        .singleOrNull;
    if (match != null) return match.$1;
    if (terms.isEmpty) {
      unavailable('没有可核实的学期。');
    } else {
      choose = true;
      note = '请按列表中的学期名称或代码重新筛选。';
      for (final (code, name) in terms) {
        add(name, code);
      }
    }
    return null;
  }

  Future<void> grades() async {
    final graduate = store.effectiveGraduate == true;
    String? code;
    if (!graduate && selection.term.isNotEmpty) {
      final terms = await core(CoreSlotId.scheduleTerms, store.scheduleTerms);
      if (terms == null) return;
      code = _selectTerm([
        for (final d in terms.details)
          if (d.presentation case TermPresentation t when t.code.isNotEmpty)
            (t.code, d.title),
      ]);
      if (code == null) return;
    }
    final result = graduate
        ? await feature(const GradesOverviewKey())
        : code != null
        ? await feature(GradesTermKey(code))
        : await core(CoreSlotId.grades, store.grades);
    if (result == null) return;
    final List<GradePresentation> courses;
    final GraduateGradeStatistics? statistics;
    if (result.overview case GradesTermOverview info) {
      if (code != null && info.termCode != code) {
        unavailable('返回的学期与所选学期不符。');
        return;
      }
      courses = info.grades;
      range = info.termCode;
      statistics = info.statistics;
    } else if (result.overview case GraduateGradesOverview info) {
      if (selection.term.isEmpty) {
        courses = info.grades;
        range = '研究生成绩总览';
        statistics = info.statistics;
      } else {
        final target = _selectTerm([
          for (final t in info.terms) (t.code, t.name),
        ]);
        if (target == null) return;
        final term = info.terms.singleWhere((t) => t.code == target);
        courses = info.grades.where((g) => g.termCode == target).toList();
        range = term.name;
        statistics = term.statistics;
      }
    } else {
      unavailable('暂时无法确认成绩范围。');
      return;
    }
    final selected = courses
        .where((g) => matches([g.courseName, g.courseType]))
        .toList();
    if (selected.isEmpty) return;
    final aggregate = selection.filter.trim().isEmpty && statistics != null;
    final stats = aggregate
        ? GradeStatistics.fromGraduate(statistics, selected)
        : GradeStatistics.calculate(selected);
    final hasCredits = selected.every((g) => g.credit != null);
    add(
      '${selected.length} 门课程',
      _join([
        if (hasCredits) '课程学分合计 ${_number(stats.totalCredits)}',
        if (stats.gpa != null &&
            (aggregate || store.effectiveGraduate == false))
          '${aggregate ? "本机统计" : "本机估算"} GPA ${_number(stats.gpa)}',
      ]),
    );
    note = '学分按所列课程统计，含待出分课程，不代表已获学分或毕业达标。';
    for (final g in selected) {
      add(
        g.courseName ?? '未提供课程名',
        _join([
          g.score ?? '待出分',
          if (g.credit != null) '${_number(g.credit)} 学分',
          if (g.gradePoint != null) '绩点 ${g.gradePoint}',
        ]),
        source: g.termCode,
      );
    }
  }

  Future<void> boya(DynamicResourceKey? key) async {
    if (store.effectiveGraduate == true) {
      unavailable('博雅课程仅面向本科生。');
      return;
    }
    final result = key == null
        ? await core(CoreSlotId.bykcChosen, store.bykcChosen)
        : await feature(key);
    if (result == null) return;
    if (topic == AiReadTopic.boya) {
      final available = result.details
          .map((d) => d.presentation)
          .whereType<BykcCoursePresentation>()
          .where(
            (c) =>
                c.status == BykcCourseStatus.available &&
                c.selected != true &&
                matches([
                  c.courseName,
                  c.courseTeacher,
                  c.categoryDisplayName,
                  c.coursePosition,
                  ...c.audienceCampuses,
                ]),
          )
          .toList();
      // 仅用学校明确提供的人数排序，余量未知时保留为候选，不推断报名资格。
      int seats(BykcCoursePresentation c) =>
          c.courseMaxCount == null || c.courseCurrentCount == null
          ? -1
          : c.courseMaxCount! - c.courseCurrentCount!;
      available.sort((a, b) => seats(b).compareTo(seats(a)));
      for (final c in available) {
        add(
          c.courseName,
          _join([
            c.categoryDisplayName,
            c.courseTeacher,
            c.courseStartDate,
            if (seats(c) >= 0) '余 ${seats(c)} 人',
          ]),
          location: _join([c.coursePosition, ...c.audienceCampuses]),
        );
      }
      range = '第 ${selection.page} 页 · 仅看状态为可选的课程';
      note = available.isEmpty ? '本页未找到匹配的可选课程。' : '按已知剩余名额排序。请到博雅页面核对冲突和选课资格。';
      return;
    }
    if (result.overview case BykcChosenOverview chosen) {
      range = '${chosen.semesterStart} – ${chosen.semesterEnd}';
    }
    for (final detail in result.details) {
      final p = detail.presentation;
      if (p is BykcStatisticsPresentation) {
        add('总体净有效次数', _number(p.totalValidCount));
      } else if (p is BykcCategoryPresentation) {
        add(
          p.subCategoryName ?? p.categoryName ?? detail.title,
          '通过 ${_number(p.passedCount)} / 要求 ${_number(p.requiredCount)} · ${switch (p.qualified) {
            true => "已达标",
            false => "未达标",
            null => "学校未给出达标结论",
          }}',
        );
      } else if (p is BykcChosenPresentation &&
          matches([p.courseName, p.category, p.subCategory])) {
        add(
          p.courseName,
          _join([
            p.subCategory,
            p.courseTeacher,
            p.courseStartDate,
            if (p.score != null) '成绩 ${p.score}',
          ]),
          location: p.coursePosition,
        );
      }
    }
  }

  Future<void> course() async {
    final hub = await core(CoreSlotId.courseHub, store.courseHub);
    if (hub == null) return;
    range = hub.termName ?? hub.termCode ?? '课程汇总';
    for (final MapEntry(key: source, value: status) in hub.sources.entries) {
      if (status.state != CourseHubSourceState.ready &&
          status.state != CourseHubSourceState.notApplicable) {
        partial = true;
        final label = switch (source) {
          CourseHubSource.schedule => '课表',
          CourseHubSource.spocCourses => 'SPOC 课程',
          CourseHubSource.spocAssignments => 'SPOC 作业',
          CourseHubSource.judgeAssignments => '希冀作业',
          CourseHubSource.exams => '考试',
          CourseHubSource.grades => '成绩',
        };
        coverage.add(
          status.state == CourseHubSourceState.failed
              ? '$label读取失败'
              : '$label资料不全',
        );
      }
    }
    for (final c in hub.courses) {
      if (!matches([c.name, ...c.teachers])) continue;
      final next = c.nextClass;
      add(
        c.name,
        _join([
          c.teachers.join('、'),
          if (c.credit != null) '${c.credit} 学分',
          if (next != null) '下次 ${next.start}',
          if (c.exams.isNotEmpty) '考试 ${c.exams.length} 项',
          '已关联作业 ${c.assignments.length} 项',
        ]),
        location: next?.place,
      );
      if (selection.filter.trim().isNotEmpty) {
        for (final a in c.assignments) {
          add(a.detail.title, a.courseName ?? c.name, source: a.feature.title);
        }
      }
    }
  }
}
