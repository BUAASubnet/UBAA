part of 'backend.dart';

extension _AcademicInspection on _InspectionData {
  List<FeatureDetail> _academicDetails(FeatureId feature, FeatureQuery q) =>
      const <FeatureDetail>[];

  ReadResult<List<Term>> readScheduleTerms() => const ReadResult<List<Term>>(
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

  ReadResult<List<Week>> readScheduleWeeks(String term) {
    // 以今天为第 8 周动态生成 18 周，首页明日课表与周课表都能取到当前日期。
    final today = DateTime.now();
    final monday = DateTime(
      today.year,
      today.month,
      today.day,
    ).subtract(Duration(days: today.weekday - 1 + 7 * 7));
    String day(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return ReadResult<List<Week>>(
      resolvedRoute: ConnectionMode.direct,
      data: <Week>[
        for (var week = 1; week <= 18; week++)
          Week(
            term: term,
            serialNumber: week,
            curWeek: week == 8,
            name: '第 $week 周',
            startDate: day(monday.add(Duration(days: 7 * (week - 1)))),
            endDate: day(monday.add(Duration(days: 7 * (week - 1) + 6))),
          ),
      ],
    );
  }

  ReadResult<BridgeTodaySchedule> readScheduleToday() =>
      ReadResult<BridgeTodaySchedule>(
        resolvedRoute: ConnectionMode.direct,
        data: BridgeTodaySchedule(
          date: homeDateKey(homeCampusTime(DateTime.now())),
          classes: const <TodayClass>[
            TodayClass(
              bizName: '数据结构与算法',
              shortName: 'CS-DEMO-01',
              time: '08:00–09:35',
              place: '合成教学楼 A203',
            ),
            TodayClass(
              bizName: '大学物理实验',
              shortName: 'PH-DEMO-02',
              time: '14:00–15:35',
              place: '合成实验楼 B105',
            ),
          ],
        ),
      );

  ReadResult<WeeklySchedule> readScheduleWeek(String term, int week) =>
      ReadResult<WeeklySchedule>(
        resolvedRoute: ConnectionMode.direct,
        data: WeeklySchedule(
          code: term,
          name: '',
          sectionTimes: const <SectionTime>[],
          arrangedList: <CourseClass>[
            CourseClass(
              courseCode: 'CS-DEMO-01',
              courseName: '数据结构与算法',
              dayOfWeek: 2,
              beginSection: 1,
              endSection: 2,
              beginTime: '08:00',
              endTime: '09:35',
              placeName: '合成教学楼 A203',
              weeksAndTeachers: '第 $week 周 · 示例教师甲',
              credit: '4.0',
            ),
            const CourseClass(
              courseCode: 'PH-DEMO-02',
              courseName: '大学物理实验',
              dayOfWeek: 4,
              beginSection: 5,
              endSection: 6,
              beginTime: '14:00',
              endTime: '15:35',
              placeName: '合成实验楼 B105',
              teachingTarget: '合成班级',
            ),
            if (_state == 'long' || _state == 'many')
              const CourseClass(
                courseCode: 'LAB-DEMO-03',
                courseName: '跨学科实践（时间待确认）',
                dayOfWeek: 9,
                placeName: '合成实践中心',
              ),
          ],
        ),
      );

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
