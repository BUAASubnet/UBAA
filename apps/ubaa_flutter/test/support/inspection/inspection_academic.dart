part of 'backend.dart';

extension _AcademicInspection on _InspectionData {
  List<FeatureDetail> _academicDetails(FeatureId feature, FeatureQuery q) {
    switch (feature) {
      case FeatureId.schedule:
        if (q.view == FeatureQueryView.scheduleTerms) {
          return [
            for (final (code, name, current, index) in [
              ('2026-2027-1', '2026–2027 学年秋季学期', true, 1),
              ('2025-2026-2', '2025–2026 学年春季学期', false, 2),
            ])
              _item(
                name,
                {'学期编码': code, '当前学期': current ? '是' : '否'},
                presentation: TermPresentation(
                  code: code,
                  selected: current,
                  index: index,
                ),
                readNavigation: FeatureReadNavigation(
                  feature: feature,
                  query: FeatureQuery(
                    view: FeatureQueryView.scheduleWeeks,
                    term: code,
                  ),
                ),
              ),
          ];
        }
        if (q.view == FeatureQueryView.scheduleWeeks) {
          final term = _required(q.term);
          // 以今天为第 8 周动态生成 18 周，首页明日课表与周课表都能取到当前日期。
          final today = DateTime.now();
          final monday = DateTime(
            today.year,
            today.month,
            today.day,
          ).subtract(Duration(days: today.weekday - 1 + 7 * 7));
          String day(DateTime d) =>
              '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
          return [
            for (var week = 1; week <= 18; week++)
              _item(
                '第 $week 周',
                {'周次': '$week', '当前周': week == 8 ? '是' : '否'},
                presentation: WeekPresentation(
                  requestTerm: term,
                  responseTerm: term,
                  number: week,
                  current: week == 8,
                  startDate: day(monday.add(Duration(days: 7 * (week - 1)))),
                  endDate: day(monday.add(Duration(days: 7 * (week - 1) + 6))),
                ),
                readNavigation: FeatureReadNavigation(
                  feature: feature,
                  query: FeatureQuery(
                    view: FeatureQueryView.scheduleWeek,
                    term: term,
                    week: week,
                  ),
                ),
              ),
          ];
        }
        final weekly =
            q.view == FeatureQueryView.scheduleWeek ||
            (q.term != null && q.week != null);
        return [
          _item(
            '数据结构与算法',
            {'时间': '08:00–09:35', '地点': '合成教学楼 A203'},
            subtitle: 'CS-DEMO-01',
            presentation: weekly
                ? ScheduleCoursePresentation(
                    courseCode: 'CS-DEMO-01',
                    dayOfWeek: 2,
                    beginSection: 1,
                    endSection: 2,
                    beginTime: '08:00',
                    endTime: '09:35',
                    place: '合成教学楼 A203',
                    weeksAndTeachers: '第 ${q.week} 周 · 示例教师甲',
                    credit: '4.0',
                  )
                : const TodayCoursePresentation(
                    time: '08:00–09:35',
                    place: '合成教学楼 A203',
                  ),
          ),
          _item(
            '大学物理实验',
            {'时间': '14:00–15:35', '地点': '合成实验楼 B105'},
            subtitle: 'PH-DEMO-02',
            presentation: weekly
                ? const ScheduleCoursePresentation(
                    courseCode: 'PH-DEMO-02',
                    dayOfWeek: 4,
                    beginSection: 5,
                    endSection: 6,
                    beginTime: '14:00',
                    endTime: '15:35',
                    place: '合成实验楼 B105',
                    teachingTarget: '合成班级',
                  )
                : const TodayCoursePresentation(
                    time: '14:00–15:35',
                    place: '合成实验楼 B105',
                  ),
          ),
          // 时间待定课程会让首页单日课表整体判为不完整，只在边界状态里出现。
          if (weekly && (_state == 'long' || _state == 'many'))
            _item(
              '跨学科实践（时间待确认）',
              {'地点': '合成实践中心'},
              presentation: const ScheduleCoursePresentation(
                courseCode: 'LAB-DEMO-03',
                dayOfWeek: 9,
                place: '合成实践中心',
              ),
            ),
        ];
      case FeatureId.exam:
      case FeatureId.grades:
      case FeatureId.classroom:
        return const <FeatureDetail>[];
      default:
        throw StateError('非学业巡检领域');
    }
  }

  ReadResult<ExamArrangement> readExams(String? term) =>
      ReadResult<ExamArrangement>(
        resolvedRoute: ConnectionMode.direct,
        evidence: DataEvidence(
          accountId: 'inspection',
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: true,
          savedForOffline: false,
          scopeTerm: term ?? '2026-2027-1',
        ),
        data: const ExamArrangement(
          arranged: <Exam>[
            Exam(
              courseName: '线性代数',
              examDate: '2026-12-23',
              startTime: '09:00',
              examPlace: '合成教学楼 A301',
              examSeatNo: '18',
              examType: '期末考试',
            ),
          ],
          notArranged: <Exam>[Exam(courseName: '概率论（时间待安排）', examType: '期末考试')],
        ),
      );

  ReadResult<List<Term>> readExamTerms() => const ReadResult<List<Term>>(
    resolvedRoute: ConnectionMode.direct,
    data: <Term>[
      Term(
        itemCode: '2026-2027-1',
        itemName: '2026–2027 学年秋季学期',
        selected: true,
        itemIndex: 1,
      ),
      Term(
        itemCode: '2025-2026-2',
        itemName: '2025–2026 学年春季学期',
        selected: false,
        itemIndex: 2,
      ),
    ],
  );

  ReadResult<GradeData> readGrades(String? term) {
    final code = term ?? '2026-2027-1';
    return ReadResult<GradeData>(
      resolvedRoute: ConnectionMode.direct,
      data: GradeData(
        termCode: code,
        grades: <Grade>[
          Grade(
            courseName: '程序设计基础',
            courseCode: 'CS-DEMO-00',
            score: '92',
            gradePoint: '3.8',
            credit: 4.0,
            courseType: '专业必修',
            termCode: code,
          ),
          const Grade(
            courseName: '综合实践',
            score: '通过',
            gradePoint: '优秀',
            credit: 2.0,
          ),
          const Grade(courseName: '学术写作', credit: 1.5),
        ],
      ),
    );
  }
}
