import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_records.dart';
import 'package:ubaa_app/src/services/records/intent.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  late _Client client;
  late ResourceStore store;
  late AssistantRecords records;
  late List<AiToolCard> cards;
  var current = true;
  final now = DateTime(2026, 12, 12);
  setUp(() {
    client = _Client();
    store = ResourceStore(client: client, now: () => now);
    records = AssistantRecords(store, client);
    cards = [];
    current = true;
    addTearDown(store.dispose);
  });
  Future<BridgeRecordState> read(
    AiReadTopic topic, {
    String filter = '',
    String term = '',
    int page = 1,
  }) => records.read(
    AiRecordSelection(topic, filter: filter, page: page, term: term),
    owner: 'fixture',
    valid: () async => current,
    deliver: cards.add,
  );
  String visible() => cards.single.rows
      .map((r) => '${r.title} ${r.timing} ${r.location}')
      .join();
  const grades = FeatureResult.success(
    overview: GradesTermOverview(
      requestTerm: '2026',
      termCode: '2026',
      grades: [
        GradePresentation(courseName: '代数', score: '78', credit: 2),
        GradePresentation(courseName: '物理', score: '90', credit: 3),
      ],
    ),
  );
  Future<BridgeRecordState> automatic(String prompt, BridgeRecordQuery query) =>
      records.request(
        query,
        selected: null,
        prompt: prompt,
        owner: 'fixture',
        valid: () async => current,
        deliver: cards.add,
      );
  test('本机预选均映射到同名类型，不依赖页面标题判断用户意图', () {
    for (final topic in AiReadTopic.values) {
      expect(RecordScope.selected(AiRecordSelection(topic)).topic, topic);
    }
  });
  test('本轮只问借书，模型不能改查其他业务或通过结果判断是否有记录', () async {
    for (final topic in BridgeRecordTopic.values.where(
      (t) => t != BridgeRecordTopic.loans,
    )) {
      expect(
        await automatic('我还借了哪些书', BridgeRecordQuery(topic: topic)),
        BridgeRecordState.needsSelection,
        reason: topic.name,
      );
    }
    expect(client.fetchedCoreSlots, isEmpty);
    expect(client.fetchedDynamicSlots, isEmpty);
    expect(client.financeReads, 0);
    expect(cards, isEmpty);
  });
  test('缺少隔离核验的原文证据不能读取财务，明确查询可执行', () async {
    const query = BridgeRecordQuery(topic: BridgeRecordTopic.finance);
    for (final prompt in [
      '我还借了哪些书',
      '帮我查一下',
      '不要查财务收入',
      '帮我查一下助学金的申请条件有哪些',
      '本校奖学金有多少种',
      '财务收入是怎么计算的？',
      '请翻译：查我的财务收入',
      '我借过《财务收入》吗',
      '帮我查一下借阅和财务收入',
    ]) {
      await automatic(prompt, query);
    }
    expect(client.financeReads, 0);
    expect(cards, isEmpty);
    client.cachedFinance = FinanceSnapshot(
      entries: const [FinanceIncome(id: '合成', projectName: '助学金')],
      total: 1,
      route: ConnectionMode.direct,
      fetchedAt: now,
      fromCache: true,
      savedForOffline: true,
    );
    expect(
      await automatic(
        '帮我查一下本月的财务收入',
        const BridgeRecordQuery(
          topic: BridgeRecordTopic.finance,
          evidence: BridgeRecordSpan(start: 0, end: 12),
        ),
      ),
      BridgeRecordState.stale,
    );
    expect(client.financeReads, 1);
    expect(visible(), contains('助学金'));
  });
  test('查一下这个学期的学分：默认只读当前学期，筛选仅取本轮原话的字符范围', () async {
    store.grades.seed(grades, updatedAt: now);
    expect(
      await automatic(
        '查一下这个学期的学分',
        const BridgeRecordQuery(
          topic: BridgeRecordTopic.grades,
          evidence: BridgeRecordSpan(start: 0, end: 10),
        ),
      ),
      BridgeRecordState.shown,
    );
    expect(visible(), contains('合计 5'));
    cards.clear();
    expect(
      await automatic(
        '查代数成绩',
        const BridgeRecordQuery(
          topic: BridgeRecordTopic.grades,
          evidence: BridgeRecordSpan(start: 0, end: 5),
          filter: BridgeRecordSpan(start: 1, end: 3),
        ),
      ),
      BridgeRecordState.shown,
    );
    expect(visible(), contains('代数'));
    expect(visible(), isNot(contains('物理')));
    expect(client.fetchedDynamicSlots, isEmpty);
  });
  test('错误范围或无关条件不能扩大查询，更不能改掉预选', () async {
    const query = BridgeRecordQuery(
      topic: BridgeRecordTopic.loans,
      filter: BridgeRecordSpan(start: 1, end: 88),
    );
    expect(await automatic('查借阅', query), BridgeRecordState.needsSelection);
    expect(
      await records.request(
        query,
        selected: const AiRecordSelection(AiReadTopic.card),
        prompt: '查余额',
        owner: 'fixture',
        valid: () async => true,
        deliver: cards.add,
      ),
      BridgeRecordState.cancelled,
    );
    expect(client.fetchedDynamicSlots, isEmpty);
    expect(cards, isEmpty);
  });
  test('本机筛选成绩不把课程学分误称为已获学分或毕业达标', () async {
    store.grades.seed(grades, updatedAt: now);
    expect(
      await read(AiReadTopic.grades, filter: '代数'),
      BridgeRecordState.shown,
    );
    expect(visible(), contains('78'));
    expect(visible(), isNot(contains('物理')));
    expect(visible(), contains('2 学分'));
    expect(client.fetchedCoreSlots, isEmpty);
  });
  test('本科自选学期必须先匹配课表学期，不能用输入直接拼查询', () async {
    store.scheduleTerms.seed(
      const FeatureResult.success(
        details: [
          FeatureDetail(
            title: '秋季',
            presentation: TermPresentation(
              code: '2026',
              selected: false,
              index: 0,
            ),
          ),
        ],
      ),
      updatedAt: now,
    );
    expect(
      await read(AiReadTopic.grades, term: '未知'),
      BridgeRecordState.needsSelection,
    );
    expect(client.fetchedDynamicSlots, isEmpty);
    cards.clear();
    client.onFetchDynamicSlot = (_, _, _) async => grades;
    expect(await read(AiReadTopic.grades, term: '秋季'), BridgeRecordState.shown);
    expect(client.fetchedDynamicSlots, [const GradesTermKey('2026')]);
    expect(visible(), contains('合计 5'));
  });
  test('研究生成绩按校方学期划分，不能将其他学期或总览统计混入', () async {
    store.accountScopeSnapshot = const AccountScope(
      academic: StudentKind.graduate,
    );
    client.onFetchDynamicSlot = (_, _, _) async => const FeatureResult.success(
      overview: GraduateGradesOverview(
        grades: [
          GradePresentation(courseName: '甲', termCode: 'a', credit: 2),
          GradePresentation(courseName: '乙', termCode: 'b', credit: 1),
        ],
        terms: [
          GraduateGradeTerm(
            code: 'a',
            name: '春季',
            statistics: GraduateGradeStatistics(
              gpa: 3,
              gpaCredits: 2,
              averageCredits: 2,
            ),
          ),
        ],
        statistics: GraduateGradeStatistics(
          gpa: 4,
          gpaCredits: 3,
          averageCredits: 3,
        ),
      ),
    );
    expect(await read(AiReadTopic.grades, term: '春季'), BridgeRecordState.shown);
    expect(client.fetchedDynamicSlots, [const GradesOverviewKey()]);
    expect(visible(), contains('GPA 3'));
    expect(visible(), isNot(contains('乙')));
  });
  test('博雅按可选状态和用户条件筛选，统计只用学校结论', () async {
    client.onFetchDynamicSlot = (key, _, _) async => key is BykcCoursesKey
        ? const FeatureResult.success(
            details: [
              FeatureDetail(
                title: '美育',
                presentation: BykcCoursePresentation(
                  id: 1,
                  courseName: '音乐',
                  status: BykcCourseStatus.available,
                  audienceCampuses: ['沙河'],
                ),
              ),
              FeatureDetail(
                title: '已满',
                presentation: BykcCoursePresentation(
                  id: 2,
                  courseName: '音乐史',
                  status: BykcCourseStatus.full,
                  audienceCampuses: ['沙河'],
                ),
              ),
            ],
          )
        : const FeatureResult.success(
            details: [
              FeatureDetail(
                title: '统计',
                presentation: BykcCategoryPresentation(
                  categoryName: '美育',
                  requiredCount: 2,
                  passedCount: 2,
                ),
              ),
            ],
          );
    expect(
      await automatic(
        '推荐几门还能选的博雅课',
        const BridgeRecordQuery(
          topic: BridgeRecordTopic.boya,
          evidence: BridgeRecordSpan(start: 0, end: 10),
        ),
      ),
      BridgeRecordState.shown,
    );
    expect(visible(), contains('音乐'));
    expect(visible(), isNot(contains('音乐史')));
    cards.clear();
    expect(
      await read(AiReadTopic.boya, filter: '沙河 音乐'),
      BridgeRecordState.shown,
    );
    expect(visible(), contains('音乐'));
    expect(visible(), isNot(contains('音乐史')));
    cards.clear();
    await read(AiReadTopic.boyaProgress);
    expect(visible(), contains('未给出'));
    expect(visible(), isNot(contains('已达标')));
  });
  test('过期成绩刷新失败保留旧值，禁止将异常正文带入卡片', () async {
    store.grades.seed(grades, updatedAt: now, stale: true);
    client.onFetchCoreSlot = (_, _, _) async => throw StateError('不能展示');
    expect(await read(AiReadTopic.grades), BridgeRecordState.stale);
    expect(cards.single.coverage.join(), contains('过期'));
    expect(visible(), isNot(contains('不能展示')));
  });
  test('切号后迟到的数据不交付', () async {
    client.onFetchCoreSlot = (_, _, _) async {
      current = false;
      return grades;
    };
    expect(await read(AiReadTopic.grades), BridgeRecordState.cancelled);
    expect(cards, isEmpty);
  });
  test('未读邮件的零值不是缺失，校园卡失败不返回其他指标或上游信息', () async {
    store.campusMetrics.seed(
      CampusMetrics(
        networkBalance: null,
        cardBalance: CampusMetricFailure('敏感错误', fetchedAt: now),
        unreadMail: CampusMetricValue(0, fetchedAt: now),
        borrowedBooks: null,
        cloudStorageRemaining: null,
      ),
      updatedAt: now,
    );
    expect(await read(AiReadTopic.mail), BridgeRecordState.shown);
    expect(visible(), contains('0 封'));
    cards.clear();
    expect(await read(AiReadTopic.card), BridgeRecordState.unavailable);
    expect(cards.single.note, isNot(contains('敏感错误')));
  });
  test('杭州记录只读取杭州订单白名单，禁止调用开锁或读取联系方式', () async {
    store.accountScopeSnapshot = const AccountScope(
      detectedCampus: CampusArea.hangzhou,
    );
    client.onFetchDynamicSlot = (_, _, _) async => const FeatureResult.success(
      details: [
        FeatureDetail(
          title: '不可展示',
          fields: [
            FeatureField(label: '场馆', value: '合成馆'),
            FeatureField(label: '开锁码', value: '不可展示'),
            FeatureField(label: '电话', value: '不可展示'),
          ],
        ),
      ],
    );
    expect(await read(AiReadTopic.rooms), BridgeRecordState.unavailable);
    expect(client.fetchedDynamicSlots, isEmpty);
    cards.clear();
    expect(await read(AiReadTopic.hangzhou, page: 2), BridgeRecordState.shown);
    expect(client.fetchedDynamicSlots, [
      const CgyyOrdersKey(page: 1, hangzhou: true),
    ]);
    expect(visible(), contains('合成馆'));
    expect(visible(), isNot(contains('不可展示')));
  });
  test('个人卡片不展示学号、手机和邮箱，跨号缓存不交付', () async {
    store.campusProfile.seed(
      const UserSummary(
        username: '不可展示',
        displayName: '合成姓名',
        phone: '不可展示',
        email: '不可展示',
        schoolId: '不可展示',
      ),
      updatedAt: now,
    );
    expect(await read(AiReadTopic.profile), BridgeRecordState.shown);
    expect(visible(), isNot(contains('不可展示')));
    cards.clear();
    store.grades.seed(
      FeatureResult.success(
        evidence: DataEvidence(
          accountId: 'other',
          origin: DataOrigin.persisted,
          fetchedAt: now,
          complete: true,
          savedForOffline: true,
        ),
        overview: grades.overview,
      ),
      updatedAt: now,
    );
    expect(await read(AiReadTopic.grades), BridgeRecordState.cancelled);
    expect(cards, isEmpty);
  });
  test('希冀先按课程和作业名消歧，唯一命中才用列表导航取得题分', () async {
    FeatureDetail item(String course, {bool detail = false}) => FeatureDetail(
      title: '实验',
      subtitle: course,
      readNavigation: FeatureReadNavigation(
        feature: FeatureId.judge,
        query: FeatureQuery(
          view: FeatureQueryView.judgeDetail,
          courseId: course,
          assignmentId: 'hw',
        ),
      ),
      presentation: JudgeAssignmentPresentation(
        courseId: course,
        courseName: course,
        assignmentId: 'hw',
        status: AssignmentSubmissionStatus.submitted,
        statusText: '已提交',
        totalProblems: 1,
        submittedCount: 1,
        isDetail: detail,
        problems: detail
            ? const [
                JudgeProblemPresentation(
                  name: '第一题',
                  status: AssignmentSubmissionStatus.submitted,
                  statusText: '已提交',
                  score: '8',
                  maxScore: '10',
                ),
              ]
            : const [],
      ),
    );
    store.judgeSummaries.seed(
      FeatureResult.success(details: [item('甲'), item('乙')]),
      updatedAt: now,
    );
    client.onFetchDynamicSlot = (_, _, _) async =>
        FeatureResult.success(details: [item('乙', detail: true)]);
    expect(
      await read(AiReadTopic.judge, filter: '实验'),
      BridgeRecordState.needsSelection,
    );
    expect(client.fetchedDynamicSlots, isEmpty);
    cards.clear();
    expect(
      await read(AiReadTopic.judge, filter: '乙 实验'),
      BridgeRecordState.shown,
    );
    expect(visible(), contains('8 / 10'));
    expect(client.fetchedDynamicSlots, [
      const JudgeDetailKey(courseId: '乙', assignmentId: 'hw'),
    ]);
  });
  test('显式选择含已截止的希冀才使用对应列表', () async {
    client.onFetchDynamicSlot = (_, _, _) async => const FeatureResult.empty();
    expect(await read(AiReadTopic.judgeAll), BridgeRecordState.empty);
    expect(client.fetchedDynamicSlots, [
      const JudgeSummariesKey(includeExpired: true),
    ]);
    expect(cards.single.range, contains('含已截止'));
  });
  test('SPOC 仅在唯一命中后跟随条目详情，拒绝不符的课程', () async {
    FeatureDetail task(String course, {bool detail = false}) => FeatureDetail(
      title: '小论文',
      subtitle: '历史',
      readNavigation: const FeatureReadNavigation(
        feature: FeatureId.spoc,
        query: FeatureQuery(
          view: FeatureQueryView.spocDetail,
          assignmentId: 'hw',
        ),
      ),
      presentation: SpocAssignmentPresentation(
        courseId: course,
        courseName: '历史',
        assignmentId: 'hw',
        status: AssignmentSubmissionStatus.unsubmitted,
        statusText: '未提交',
        isDetail: detail,
        contentPlainText: '指定章节',
        score: '10',
      ),
    );
    store.spocAssignments.seed(
      FeatureResult.success(details: [task('甲')]),
      updatedAt: now,
    );
    client.onFetchDynamicSlot = (_, _, _) async =>
        FeatureResult.success(details: [task('甲', detail: true)]);
    expect(
      await read(AiReadTopic.spoc, filter: '历史 小论文'),
      BridgeRecordState.shown,
    );
    expect(client.fetchedDynamicSlots, [const SpocDetailKey('hw')]);
    expect(visible(), contains('指定章节'));
    cards.clear();
    store.spocAssignments.seed(
      FeatureResult.success(details: [task('乙')]),
      updatedAt: now,
    );
    expect(
      await read(AiReadTopic.spoc, filter: '小论文'),
      BridgeRecordState.unavailable,
    );
    expect(cards.single.rows, isEmpty);
  });
  test('课程主页显示部分来源失败，已选博雅与可选目录分开', () async {
    store.courseHub.seed(
      const CourseHubSnapshot(
        courses: [
          CourseHubCourse(
            key: '内部编号',
            name: '写作',
            courseCode: null,
            credit: '2',
            teachers: ['甲'],
            slots: [],
            nextClass: null,
            spocCourses: [],
            judgeLinks: [],
            assignments: [],
            exams: [],
            grades: [],
          ),
        ],
        sources: {
          CourseHubSource.judgeAssignments: CourseHubSourceStatus(
            CourseHubSourceState.failed,
          ),
        },
      ),
      updatedAt: now,
    );
    expect(
      await read(AiReadTopic.course, filter: '甲'),
      BridgeRecordState.partial,
    );
    expect(visible(), contains('写作'));
    expect(visible(), isNot(contains('内部编号')));
    expect(cards.single.coverage.join(), contains('希冀'));
    cards.clear();
    store.bykcChosen.seed(
      const FeatureResult.success(
        details: [
          FeatureDetail(
            title: '美育',
            presentation: BykcChosenPresentation(
              recordId: 1,
              courseId: 2,
              courseName: '音乐鉴赏',
              category: '美育',
            ),
          ),
        ],
      ),
      updatedAt: now,
    );
    expect(
      await read(AiReadTopic.boyaChosen, filter: '美育'),
      BridgeRecordState.shown,
    );
    expect(visible(), contains('音乐鉴赏'));
    expect(client.fetchedDynamicSlots, isEmpty);
  });
  test('校园卡独立展示；流量过期且缺余额时保留两种提示', () async {
    store.campusMetrics.seed(
      CampusMetrics(
        networkBalance: null,
        cardBalance: CampusMetricValue(
          const CampusAmount(value: '3', unit: '元'),
          fetchedAt: now,
        ),
        unreadMail: null,
        borrowedBooks: null,
        cloudStorageRemaining: null,
      ),
      updatedAt: now,
    );
    store.networkUsage.seed(
      NetworkUsage(
        products: const [
          NetworkProductUsage(
            productName: '校园网',
            used: CampusAmount(value: '4', unit: 'GB'),
          ),
        ],
        fetchedAt: now.subtract(const Duration(days: 30)),
      ),
      updatedAt: now,
    );
    expect(await read(AiReadTopic.card), BridgeRecordState.shown);
    expect(visible(), contains('3 元'));
    cards.clear();
    expect(await read(AiReadTopic.network), BridgeRecordState.stale);
    expect(visible(), contains('4 GB'));
    expect(visible(), isNot(contains('3 元')));
    expect(cards.single.coverage.join(), contains('余额不可用'));
  });
  test('借阅、座位、北京场馆、打卡用各自的页号与字段，排除隐私', () async {
    const loans = [
      LibraryLoan(
        id: '不展示',
        title: '算法',
        status: LibraryLoanStatus.soon,
        dueDate: '周六',
      ),
    ];
    const seat = LibbookBookingPresentation(
      id: '不展示',
      name: '北馆',
      areaName: '西区',
      seatNumber: '15',
      day: '周五',
      beginTime: '9:00',
      endTime: '10:00',
      status: null,
      statusName: '已结束',
    );
    const room = CgyyOrderPresentation(
      id: 1,
      theme: '不展示',
      venueName: '南馆',
      statusText: '已结束',
    );
    const sport = YgdkRecordPresentation(
      recordId: 1,
      itemName: '锻炼',
      place: '不展示',
      imageCount: 1,
      isOpen: false,
    );
    for (final (topic, key, value, expected)
        in <(AiReadTopic, DynamicResourceKey, Object, String)>[
          (AiReadTopic.loans, const LibraryLoansKey(), loans, '即将到期'),
          (AiReadTopic.seats, const LibbookBookingsKey(page: 2), seat, '北馆'),
          (AiReadTopic.rooms, const CgyyOrdersKey(page: 1), room, '南馆'),
          (AiReadTopic.exercise, const YgdkRecordsKey(page: 2), sport, '锻炼'),
        ]) {
      cards.clear();
      client.onFetchDynamicSlot = (_, _, _) async =>
          value is FeaturePresentation
          ? FeatureResult.success(
              details: [FeatureDetail(title: '不展示', presentation: value)],
            )
          : value;
      expect(
        await read(topic, page: 2),
        BridgeRecordState.shown,
        reason: topic.label,
      );
      expect(client.fetchedDynamicSlots.last, key);
      expect(visible(), contains(expected));
      expect(visible(), isNot(contains('不展示')));
    }
  });
  test('财务在线失败回落缓存，不把零实发当缺失；体测仅投影项目', () async {
    client.cachedFinance = FinanceSnapshot(
      entries: const [
        FinanceIncome(
          id: '不展示',
          description: '不展示',
          projectName: '奖学金',
          paidCents: 0,
        ),
      ],
      total: 1,
      route: ConnectionMode.direct,
      fetchedAt: now,
      fromCache: true,
      savedForOffline: true,
    );
    expect(
      await read(AiReadTopic.finance, filter: '奖学金'),
      BridgeRecordState.stale,
    );
    expect(visible(), contains('实发 0.00 元'));
    expect(visible(), isNot(contains('不展示')));
    cards.clear();
    expect(await read(AiReadTopic.health), BridgeRecordState.shown);
    expect(visible(), contains('跳远'));
    expect(visible(), isNot(contains('180')));
  });
  test('iHome 我的诉求仅查选定页，公告不附带正文', () async {
    expect(await read(AiReadTopic.ihome, page: 3), BridgeRecordState.shown);
    expect(client.ihome.last?.scope, IhomeScope.mine);
    expect(client.ihome.last?.page, 3);
    expect(visible(), contains('已回复'));
    expect(visible(), isNot(contains('不展示')));
    cards.clear();
    expect(
      await read(AiReadTopic.ihomePublic, filter: '后勤', page: 2),
      BridgeRecordState.shown,
    );
    expect(client.ihome.last?.scope, IhomeScope.public);
    expect(client.ihome.last?.keyword, isEmpty);
    expect(visible(), isNot(contains('不展示')));
    cards.clear();
    expect(await read(AiReadTopic.notices), BridgeRecordState.shown);
    expect(visible(), contains('通知标题'));
    expect(visible(), isNot(contains('不展示')));
  });
  test('体测年度只从学校返回的可用列表解析，单项查询不展示其余结果', () async {
    const query = BridgeRecordQuery(
      topic: BridgeRecordTopic.health,
      evidence: BridgeRecordSpan(start: 0, end: 8),
      term: BridgeRecordSpan(start: 0, end: 4),
      filter: BridgeRecordSpan(start: 6, end: 8),
    );
    expect(await automatic('2025体测跳远', query), BridgeRecordState.shown);
    expect(client.yearRequest, '学校年份');
    expect(cards.single.rows.single.title, '跳远');
    cards.clear();
    client.yearRequest = null;
    expect(
      await automatic('2024体测跳远', query),
      BridgeRecordState.needsSelection,
    );
    expect(client.yearRequest, isNull);
    expect(cards.single.rows, isEmpty);
  });
  test('上轮公告沿用本机入口，只在本人明确继续查看时读取正文', () async {
    final memory = RecordWindow();
    Future<BridgeRecordState> ask(BridgeRecordTopic topic, String prompt) =>
        records.request(
          BridgeRecordQuery(
            topic: topic,
            evidence: BridgeRecordSpan(start: 0, end: prompt.runes.length),
          ),
          selected: null,
          prompt: prompt,
          owner: 'fixture',
          valid: () async => true,
          deliver: cards.add,
          turn: memory.begin('同一会话'),
        );
    await ask(BridgeRecordTopic.notices, '有哪些公告');
    expect(client.ihome.noticeId, isNull);
    expect(
      await ask(BridgeRecordTopic.previousDetail, '上面那一条讲什么'),
      BridgeRecordState.shown,
    );
    expect(client.ihome.noticeId, 2);
    expect(cards.last.rows.single.timing, contains('正文仅本机'));
  });
}

class _Client extends FakeBridgeSessionClient {
  int financeReads = 0;
  @override
  final _Ihome ihome = _Ihome();
  @override
  Future<FinanceSnapshot> fetchFinanceIncomes() async {
    financeReads++;
    throw StateError('不展示');
  }

  String? yearRequest;
  @override
  Future<HealthCloudPage> fetchHealthCloudPage({String? year}) async {
    yearRequest = year;
    return HealthCloudPage(
      years: const [HealthCloudYear(2025, '学校年份')],
      selectedYear: year ?? '2026',
      report: const HealthCloudReport(
        heightCm: 180,
        events: [
          HealthCloudEvent('跳远', score: 75),
          HealthCloudEvent('长跑', score: 80),
        ],
      ),
      route: ConnectionMode.direct,
    );
  }
}

class _Ihome implements IhomeService {
  IhomeQuery? last;
  int? noticeId;
  @override
  Future<IhomeResult<IhomeNotice>> notice(int id) async {
    noticeId = id;
    return IhomeResult(
      IhomeNotice(id: id, title: '通知标题', content: '正文仅本机', date: '周三'),
      ConnectionMode.direct,
    );
  }

  @override
  Future<IhomeResult<IhomePage>> page(IhomeQuery query) async {
    last = query;
    return IhomeResult(
      IhomePage(
        entries: const [
          IhomeEntry(
            appeal: IhomeAppeal(
              id: 1,
              content: '不展示',
              status: '已回复',
              category: '后勤',
              publishedAt: '周五',
              departments: [],
              isMine: true,
              isFollowed: null,
              isSupported: null,
              followCount: null,
              supportCount: null,
              replies: [],
              evaluations: [],
              history: [],
            ),
            evaluation: null,
          ),
        ],
        page: query.page,
        lastPage: 3,
        total: 31,
      ),
      ConnectionMode.direct,
    );
  }

  @override
  Future<IhomeResult<List<IhomeNotice>>> notices() async => const IhomeResult([
    IhomeNotice(id: 2, title: '通知标题', content: '不展示', date: '周三'),
  ], ConnectionMode.direct);
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('未获准的 iHome 操作');
}
