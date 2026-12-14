import 'package:ubaa_app/src/services/assistant_types.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_records.dart';
import 'package:ubaa_app/src/services/records/intent.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  final now = DateTime(2026, 12, 13);
  late _Client client;
  late ResourceStore store;
  late AssistantRecords reader;
  late List<AiToolCard> cards;
  var active = true;
  setUp(() {
    active = true;
    client = _Client();
    store = ResourceStore(client: client, now: () => now);
    reader = AssistantRecords(store, client);
    cards = [];
    addTearDown(store.dispose);
  });
  Future<BridgeRecordState> ask(
    String prompt,
    BridgeRecordTopic topic, {
    String? filter,
    String? extra,
    String? day,
    String? period,
  }) => reader.readScope(
    RecordScope(
      topic,
      filter: filter ?? '',
      extra: extra ?? '',
      day: day,
      period: period,
    ),
    owner: '甲',
    valid: () async => active,
    deliver: cards.add,
  );
  void loans() {
    store.dynamicSlot<List<LibraryLoan>>(const LibraryLoansKey()).seed(const [
      LibraryLoan(
        id: '隐私',
        title: '高数',
        canRenewTimes: 1,
        status: LibraryLoanStatus.soon,
      ),
      LibraryLoan(
        id: '隐私',
        title: '统计',
        author: '作者',
        dueDate: '2026-12-20',
        canRenewTimes: 0,
      ),
    ], updatedAt: now);
  }

  test('只取学校标记即将到期的在借记录', () async {
    loans();
    expect(
      await ask('快到期的先列给我', BridgeRecordTopic.dueSoon),
      BridgeRecordState.shown,
    );
    expect(cards.single.rows.single.title, '高数');
  });
  test('只问余额与容量，门户零值有效且不连带查询流量或书名', () async {
    final amount = CampusMetricValue(
      const CampusAmount(value: '0', unit: '元'),
      fetchedAt: now,
    );
    store.campusMetrics.seed(
      CampusMetrics(
        networkBalance: amount,
        cardBalance: amount,
        unreadMail: null,
        borrowedBooks: CampusMetricValue(0, fetchedAt: now),
        cloudStorageRemaining: CampusMetricValue(
          const CampusAmount(value: '5', unit: 'GB'),
          fetchedAt: now,
        ),
      ),
      updatedAt: now,
    );
    for (final (topic, value) in [
      (BridgeRecordTopic.networkBalance, '0 元'),
      (BridgeRecordTopic.cloudSpace, '5 GB'),
      (BridgeRecordTopic.loanCount, '0 本'),
    ]) {
      expect(await ask('网费还剩多少、网盘还能装多少、我借了几本', topic), BridgeRecordState.shown);
      expect(cards.last.rows.single.timing, value);
    }
    expect(client.fetchedCoreSlots, isEmpty);
    expect(client.fetchedDynamicSlots, isEmpty);
  });
  test('自动博雅范围跨页，按余量排序，学校已满与时间不符都排除', () async {
    FeatureDetail item(int id, int seats, String time) => FeatureDetail(
      title: '音乐$id',
      presentation: BykcCoursePresentation(
        id: id,
        courseName: '音乐$id',
        status: BykcCourseStatus.available,
        courseMaxCount: 8,
        courseCurrentCount: 8 - seats,
        courseStartDate: '2026-12-22 $time',
      ),
    );
    client.onFetchDynamicSlot = (key, _, _) async {
      final p = (key as BykcCoursesKey).page;
      return FeatureResult.success(
        details: p == 1
            ? [item(1, 1, '13:30'), item(2, 0, '15:00')]
            : [item(3, 3, '16:00'), item(4, 6, '08:30')],
        pagination: FeaturePagination(page: p, size: 2, total: 4),
      );
    };
    expect(
      await ask(
        '下午音乐博雅有吗',
        BridgeRecordTopic.boya,
        period: '12:00..18:00',
        filter: '音乐',
      ),
      BridgeRecordState.shown,
    );
    expect(cards.last.rows.map((r) => r.title), ['音乐3', '音乐1']);
  });
  test('杭州场馆只用对应校区来源，图书馆余座绑定查询日', () async {
    client.onFetchDynamicSlot = (key, _, _) async => key is CgyySitesKey
        ? const FeatureResult.success(
            details: [
              FeatureDetail(
                title: '合成馆',
                presentation: CgyySitePresentation(
                  id: 10,
                  siteName: '南场',
                  venueName: '合成馆',
                  campusName: '杭州',
                ),
              ),
            ],
          )
        : const FeatureResult.success(
            details: [
              FeatureDetail(
                title: '馆',
                presentation: LibbookLibraryPresentation(
                  id: '隐藏',
                  name: '北馆',
                  freeNum: 3,
                  totalNum: 7,
                  queryDate: '2026-12-23',
                  storeys: [],
                ),
              ),
            ],
          );
    expect(
      await ask('杭州有哪些场馆', BridgeRecordTopic.hangzhouVenues),
      BridgeRecordState.unavailable,
    );
    expect(client.fetchedDynamicSlots, isEmpty);
    store.accountScopeSnapshot = const AccountScope(
      detectedCampus: CampusArea.hangzhou,
    );
    expect(
      await ask('杭州有哪些场馆', BridgeRecordTopic.hangzhouVenues),
      BridgeRecordState.shown,
    );
    expect(cards.last.rows.single.title, '南场');
    expect(
      await ask(
        '2026-12-23有座吗',
        BridgeRecordTopic.libraries,
        day: '2026-12-23',
      ),
      BridgeRecordState.shown,
    );
    expect(cards.last.rows.single.timing, '空闲 3 / 7');
    expect(client.fetchedDynamicSlots, [
      const CgyySitesKey(hangzhou: true),
      const LibbookLibrariesKey('2026-12-23'),
    ]);
  });
  test('课堂用本地课程入口，不获取媒体正文或流地址', () async {
    store.spocCourses.seed(
      (await client.spocFiles.courses()).data,
      updatedAt: now,
    );
    expect(
      await ask('演示课能看回放吗', BridgeRecordTopic.classroom, filter: '演示'),
      BridgeRecordState.shown,
    );
    expect(cards.last.rows.first.timing, contains('可回放'));
    expect(cards.last.rows.first.timing, isNot(contains('https')));
  });
  test('预约到第二页才命中，按指定日期筛选，不能把首页当成全部', () async {
    client.onFetchDynamicSlot = (key, _, _) async {
      final p = (key as CgyyOrdersKey).page;
      return FeatureResult.success(
        pagination: FeaturePagination(page: p + 1, size: 1, total: 2),
        details: [
          FeatureDetail(
            title: '隐藏',
            presentation: CgyyOrderPresentation(
              id: p + 1,
              siteName: '场地$p',
              reservationDate: '2026-12-${20 + p}',
              statusText: '已约',
            ),
          ),
        ],
      );
    };
    expect(
      await ask('2026-12-21约了哪里', BridgeRecordTopic.rooms, day: '2026-12-21'),
      BridgeRecordState.shown,
    );
    expect(cards.single.rows.single.title, '场地1');
  });
  test('指定根下目录和文件时先解析真实目录再搜其内容', () async {
    expect(
      await ask('课程报告', BridgeRecordTopic.drive, filter: '课程', extra: '报告'),
      BridgeRecordState.shown,
    );
    expect(cards.single.rows.single.title, '报告.pdf');
    expect(client.bhpan.queries.map((q) => q.target), [null, '个人根', '本机句柄']);
  });
  test('明确要求博雅结合日程时排除已知冲突，并注明日程覆盖不全', () async {
    final agenda = AgendaService(_Agenda());
    await agenda.openAccount('甲');
    addTearDown(agenda.dispose);
    store.agendaService = agenda;
    store.scheduleTerms.seed(
      const FeatureResult.success(
        details: [
          FeatureDetail(
            title: '学期',
            presentation: TermPresentation(code: 'T', selected: true, index: 1),
          ),
        ],
      ),
      updatedAt: now,
    );
    client.onFetchDynamicSlot = (key, _, _) async => FeatureResult.success(
      resolvedRoute: ConnectionMode.direct,
      details: [
        for (final h in [14, 16])
          FeatureDetail(
            title: '课$h',
            presentation: BykcCoursePresentation(
              id: h,
              courseName: '课$h',
              courseStartDate: '2026-12-14 $h:00:00',
              courseEndDate: '2026-12-14 ${h + 1}:00:00',
              status: BykcCourseStatus.available,
            ),
            actions: [
              BykcSelectAction(
                courseId: h,
                eligibility: ActionEligibility.allowed,
              ),
            ],
          ),
      ],
    );
    expect(
      await ask('我时间合适的博雅有哪些', BridgeRecordTopic.boyaFit),
      BridgeRecordState.partial,
    );
    expect(cards.single.rows.single.title, '课16');
    expect(cards.single.note, contains('不完整'));
  });
}

class _Client extends FakeBridgeSessionClient {
  @override
  final _Drive bhpan = _Drive();
  @override
  final _Print cloudPrint = _Print();
}

class _Drive implements BhpanService {
  final queries = <BhpanRead>[];
  @override
  Future<BhpanPage> read(BhpanRead query) async {
    queries.add(query);
    return BhpanPage(
      items: [
        if (query.view == BhpanReadView.personalRoot)
          const BhpanItem(
            handle: '个人根',
            name: '个人文档库',
            kind: BhpanItemKind.folder,
            scope: BhpanScope.personal,
          )
        else if (query.target == '个人根') ...[
          const BhpanItem(
            handle: '根下文件',
            name: '计划书',
            kind: BhpanItemKind.file,
            scope: BhpanScope.personal,
          ),
          const BhpanItem(
            handle: '本机句柄',
            name: '课程',
            kind: BhpanItemKind.folder,
            scope: BhpanScope.personal,
          ),
        ] else
          const BhpanItem(
            handle: '隐藏',
            name: '报告.pdf',
            kind: BhpanItemKind.file,
            scope: BhpanScope.personal,
          ),
      ],
      range: BhpanListRange.unknown,
      route: ConnectionMode.direct,
      fetchedAt: DateTime(2026, 12, 13),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => fail('仅允许合成目录读取');
}

class _Print implements CloudPrintService {
  @override
  bool get isCurrent => true;
  @override
  Future<List<PrintDocument>> documents({required bool scans}) async => const [
    PrintDocument(
      id: '不展示',
      name: '作业.pdf',
      date: '今天',
      time: '15:30',
      expired: false,
    ),
  ];
  @override
  Future<List<PrintStation>> stations() async => const [
    PrintStation('合成打印点', '南馆', '在线', ['A4'], []),
  ];
  @override
  dynamic noSuchMethod(Invocation invocation) => fail('仅允许合成打印清单读取');
}

class _Agenda implements AgendaBackend {
  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<void> deactivate() async {}
  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async => AgendaQueryResult(
    entries: [
      AgendaEntry(
        timing: AgendaTiming(
          kind: AgendaTimingKind.period,
          start: agendaTime(DateTime.utc(2026, 12, 14, 14)),
          end: agendaTime(DateTime.utc(2026, 12, 14, 15)),
        ),
        soon: false,
        completed: false,
        hidden: false,
      ),
    ],
    sources: [],
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => fail('仅允许合成日程查询');
}
