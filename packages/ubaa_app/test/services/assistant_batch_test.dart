import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';
import 'package:ubaa_app/src/services/assistant_records.dart';
import 'package:ubaa_app/src/services/records/intent.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'business_fixture.dart';

const date = '2026-12-18';
const site = CgyySitePresentation(
  id: 1,
  siteName: '学术厅',
  venueName: '研讨楼',
  campusName: '校区',
  queryDate: date,
);
FeatureDetail slot(int i, {int room = 2, int? ordinal}) => FeatureDetail(
  title: '时段',
  presentation: CgyySlotPresentation(
    venueSiteId: 1,
    reservationDate: date,
    spaceId: room,
    spaceName: '一室',
    timeId: i,
    venueSpaceGroupId: 1,
    beginTime: '$i:00',
    endTime: '${i + 1}:00',
  ),
  actions: [
    CgyyReserveAction(
      venueSiteId: 1,
      reservationDate: date,
      spaceId: room,
      timeId: i,
      venueSpaceGroupId: 1,
      timeOrdinal: ordinal ?? i,
      eligibility: ActionEligibility.allowed,
    ),
  ],
);
FeatureResult day(List<FeatureDetail> slots) => businessPage([
  const FeatureDetail(
    title: '日期',
    presentation: CgyyDayPresentation(
      venueSiteId: 1,
      reservationDate: date,
      availableDates: [date],
      timeSlots: [],
      spaces: [],
    ),
  ),
  ...slots,
]);

class _Writes extends HandoffWrites {
  void Function()? afterSend;
  final sizes = <int>[];
  @override
  Future<ActionResult> evaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) async {
    sizes.add(targets.length);
    sent.addAll(targets);
    afterSend?.call();
    final uncertain = unknown && sent.length >= 2;
    return ActionResult(
      operation: WriteOperation.evaluationSubmitCourses,
      success: !uncertain,
      message: '',
      evaluationResult: EvaluationBatchResult(
        success: !uncertain,
        outcomeUnknown: uncertain,
        items: [
          for (final t in targets)
            EvaluationCourseResult(
              target: t,
              courseName: '课',
              message: '回执',
              outcome: uncertain
                  ? EvaluationCourseOutcome.outcomeUnknown
                  : EvaluationCourseOutcome.success,
            ),
        ],
      ),
    );
  }
}

FeatureDetail course(String title, {String? id}) => FeatureDetail(
  title: title,
  subtitle: '王老师',
  presentation: EvaluationCoursePresentation(
    courseId: id ?? title,
    isEvaluated: false,
  ),
  actions: [
    EvaluationSubmitAction(
      eligibility: ActionEligibility.allowed,
      target: EvaluationSubmitTarget(
        rwid: id ?? title,
        wjid: '问卷',
        kcdm: title,
      ),
    ),
  ],
);

void main() {
  late FakeBridgeSessionClient client;
  late _Writes writes;
  late AssistantBusiness business;
  setUp(() {
    client = FakeBridgeSessionClient();
    writes = _Writes();
    business = AssistantBusiness(
      client,
      writes,
      ihome: () => null,
      report: (_) {},
    );
  });
  for (final changed in [false, true]) {
    test('接力后仍要核对上轮所指场馆和多段资格：清单换序=$changed', () async {
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      final reader = AssistantRecords(store, client);
      final window = RecordWindow();
      const other = CgyySitePresentation(
        id: 2,
        siteName: '第二厅',
        venueName: '研讨楼',
        campusName: '校区',
        queryDate: date,
      );
      void list(List<CgyySitePresentation> sites) {
        client.remoteDynamicData[const CgyySitesKey()] = businessPage([
          for (final item in sites)
            FeatureDetail(title: '地点', presentation: item),
        ]);
      }

      list([other, site]);
      client.remoteDynamicData[const CgyyDayKey(siteId: 1, date: date)] = day([
        slot(13),
        slot(14),
      ]);
      final cards = <AiToolCard>[];
      await reader.request(
        const BridgeRecordQuery(
          topic: BridgeRecordTopic.venues,
          evidence: BridgeRecordSpan(start: 0, end: 2),
        ),
        selected: null,
        prompt: '场馆',
        owner: '甲',
        valid: () async => true,
        deliver: cards.add,
        turn: window.begin('会话'),
      );
      expect(cards.single.rows, hasLength(2));
      var forms = 0;
      final receipt = await business.runVerified(
        const BridgeAiBusinessDecision(
          allowChoice: false,
          preferred: [],
          fields: ['previousRow'],
          plan: BridgeAiBusinessPlan(
            operation: BridgeAiBusiness.venueReserve,
            terms: ['第二项'],
            exclude: [],
            period: '13:00-15:00',
            day: date,
          ),
        ),
        AiBusinessInteraction(
          choose: (_) async => fail('目标明确'),
          confirm: (_, _) async => fail('表单只确认一次'),
          venue: (form) async {
            forms++;
            if (changed) list([site, other]);
            return CgyySubmitInput(
              actions: form.actions,
              phone: '合成',
              theme: '讨论',
              purposeType: 1,
              joinerNum: 1,
              activityContent: '讨论',
              joiners: '合成',
              isPhilosophySocialSciences: false,
              isOffSchoolJoiner: false,
            );
          },
        ),
        prompt: '请预约第二项 $date 13:00-15:00',
        fullAccess: true,
        current: () async => true,
        sources: BusinessSources(
          previous: window.begin('会话'),
          resources: store,
        ),
      );
      expect(forms, 1, reason: receipt);
      expect(writes.sent, hasLength(changed ? 0 : 1), reason: receipt);
    });
  }
  for (final hz in [false, true]) {
    test('完整区间要交付所有时段，换房、缺段、接力后变化均不提交：杭州=$hz', () async {
      final key = CgyyDayKey(siteId: 1, date: date, hangzhou: hz);
      client.remoteDynamicData[CgyySitesKey(hangzhou: hz)] = businessPage(
        const [FeatureDetail(title: '地点', presentation: site)],
      );
      var changed = false;
      final seen = <String>[];
      void handoff(String label) {
        seen.add(label);
        if (changed) client.remoteDynamicData[key] = day([slot(13)]);
      }

      final ui = AiBusinessInteraction(
        choose: (_) async => fail('不手选'),
        confirm: (_, _) async => fail('表单确认一次'),
        venue: (form) async {
          handoff(form.label);
          return CgyySubmitInput(
            actions: form.actions,
            phone: '合成',
            theme: '讨论',
            purposeType: 1,
            joinerNum: 1,
            activityContent: '讨论',
            joiners: '合成',
            isPhilosophySocialSciences: false,
            isOffSchoolJoiner: false,
          );
        },
        hangzhou: (form) async {
          handoff(form.label);
          return HangzhouCgyySubmitInput(
            actions: form.actions,
            phone: '合成',
            challengeId: '合成',
            sliderOffsetX: 1,
            tapX: 1,
            tapY: 1,
          );
        },
      );
      Future<String> book(List<FeatureDetail> rows, String time) {
        client.remoteDynamicData[key] = day(rows);
        return business.runVerified(
          BridgeAiBusinessDecision(
            allowChoice: false,
            preferred: [],
            fields: ['space'],
            plan: BridgeAiBusinessPlan(
              operation: hz
                  ? BridgeAiBusiness.hangzhouReserve
                  : BridgeAiBusiness.venueReserve,
              terms: ['一室'],
              exclude: [],
              period: time,
              day: date,
            ),
          ),
          ui,
          prompt: '预约一室 $date $time',
          fullAccess: true,
          current: () async => true,
        );
      }

      const period = '13:00-15:00';
      await book([slot(13), slot(14, room: 3)], period);
      await book([slot(13), slot(15)], period);
      await book([slot(13), slot(14), slot(14)], period);
      if (!hz) await book([slot(13), slot(14, ordinal: 16)], period);
      expect(seen, isEmpty);
      await book([slot(14), slot(13)], period);
      expect(seen.single, contains('15:00'));
      expect(writes.sent, hasLength(1));
      final actions = hz
          ? (writes.sent.single as HangzhouCgyySubmitInput).actions
          : (writes.sent.single as CgyySubmitInput).actions;
      expect(actions.map((a) => a.timeId), [13, 14]);
      await book([slot(13), slot(14), slot(15)], '13:00-16:00');
      await book([slot(13), slot(14), slot(15)], '13:00-14:00、15:00-16:00');
      expect(writes.sent, hasLength(hz ? 3 : 1));
      if (hz)
        expect(
          (writes.sent.last as HangzhouCgyySubmitInput).actions.map(
            (a) => a.timeId,
          ),
          [13, 15],
        );
      await book([slot(13), slot(14)], '下午一点到三点');
      expect(writes.sent, hasLength(hz ? 4 : 2));
      writes.sent.removeLast();
      changed = true;
      await book([slot(13), slot(14)], period);
      expect(writes.sent, hasLength(hz ? 3 : 1));
    });
  }
  for (final hz in [true, false]) {
    test('取消按整个订单核实，不能取消仅起点相同、日期不同或接力后变更的订单 杭州=$hz', () async {
      final key = CgyyOrdersKey(hangzhou: hz);
      FeatureDetail order(int id, String end, {String? detail}) =>
          FeatureDetail(
            title: '订单',
            presentation: CgyyOrderPresentation(
              id: id,
              siteName: '学术厅',
              venueSpaceName: '一室',
              reservationDate: date,
              reservationStartDate: '$date 13:00:00',
              reservationEndDate: end,
              reservationDateDetail: detail,
              statusText: '已约',
            ),
            actions: [
              if (hz)
                HangzhouCgyyCancelAction(
                  orderId: id,
                  eligibility: ActionEligibility.allowed,
                )
              else
                CgyyCancelAction(
                  orderId: id,
                  orderStatus: 1,
                  checkStatus: 1,
                  targetOrderId: id,
                  eligibility: ActionEligibility.allowed,
                ),
            ],
          );
      Future<String> cancel({
        bool change = false,
        String period = '13:00-15:00',
      }) => business.runVerified(
        BridgeAiBusinessDecision(
          allowChoice: false,
          preferred: [],
          fields: ['space'],
          plan: BridgeAiBusinessPlan(
            operation: hz
                ? BridgeAiBusiness.hangzhouCancel
                : BridgeAiBusiness.venueCancel,
            terms: ['一室'],
            exclude: [],
            period: period,
            day: date,
          ),
        ),
        AiBusinessInteraction(
          choose: (_) async => fail('只应有一个完整匹配'),
          reason: () async => '合成',
          confirm: (_, label) async {
            if (change)
              client.remoteDynamicData[key] = businessPage([
                order(1, '$date 15:00:00', detail: '13:00-14:00、14:30-15:00'),
              ]);
            return true;
          },
        ),
        prompt: '取消一室 $date $period',
        fullAccess: false,
        current: () async => true,
      );
      client.remoteDynamicData[key] = businessPage([
        order(1, '$date 15:00:00'),
        order(2, '$date 14:00:00'),
      ]);
      await cancel(change: true);
      expect(writes.sent, isEmpty);
      await cancel();
      expect(writes.sent, isEmpty);
      if (hz) {
        await cancel(period: '13:00-14:00、14:30-15:00');
        expect(writes.sent, hasLength(1));
        writes.sent.clear();
      }
      client.remoteDynamicData[key] = businessPage([
        order(1, '2026-12-19 15:00:00'),
      ]);
      await cancel();
      expect(writes.sent, isEmpty);
      client.remoteDynamicData[key] = businessPage([
        order(1, '$date 15:00:00'),
        order(2, '$date 14:00:00'),
      ]);
      await cancel();
      expect(writes.sent, hasLength(1));
    });
  }
  test('杭州四十八段上限与北京相邻规则共用页面判断', () {
    final actions = [
      for (var i = 1; i <= 49; i++) slot(i).action<CgyyReserveAction>()!,
    ];
    expect(
      actions[47].canAppendTo(actions.take(47).toList(), hangzhou: true),
      isTrue,
    );
    expect(
      actions.last.canAppendTo(actions.take(48).toList(), hangzhou: true),
      isFalse,
    );
    expect(actions[3].canAppendTo([actions.first], hangzhou: false), isFalse);
  });
  for (final full in [false, true]) {
    test('评教按实际目标逐门核权，未知时停止并逐项回执：全权=$full', () async {
      final rows = [course('高数'), course('英语'), course('力学'), course('高数补课')];
      client.remoteCoreData[CoreSlotId.evaluation] = businessPage(rows);
      var confirmations = 0;
      final ui = AiBusinessInteraction(
        choose: (_) async => fail('不应让手选'),
        confirm: (_, _) async {
          confirmations++;
          return true;
        },
      );
      final decision = BridgeAiBusinessDecision(
        allowChoice: false,
        preferred: [],
        fields: ['batchName', 'batchName', 'batchName'],
        plan: BridgeAiBusinessPlan(
          operation: BridgeAiBusiness.evaluation,
          terms: ['高数', '英语', '力学'],
          exclude: [],
        ),
      );
      writes.unknown = true;
      Future<String> run() => business.runVerified(
        decision,
        ui,
        prompt: '帮我评教高数、英语和力学',
        fullAccess: full,
        current: () async => true,
      );
      final result = await run();
      expect(writes.sent.cast<EvaluationSubmitTarget>().map((e) => e.kcdm), [
        '高数',
        '英语',
      ]);
      expect(writes.sizes, [1, 1]);
      expect(
        client.fetchedCoreSlots.where((v) => v == CoreSlotId.evaluation),
        hasLength(4),
        reason: '列出、逐门检查、未知后只读核对',
      );
      expect(confirmations, full ? 0 : 2);
      for (final word in ['已完成', '未确认', '未执行', '英语当前显示待评']) {
        expect(result, contains(word));
      }
      await run();
      expect(writes.sent, hasLength(2));
    });
  }
  for (final change in ['撤销', '失格', '已评移出', '同名替换']) {
    test('每门评教发出前重新核准原目标，第一门后$change', () async {
      var active = true;
      client.remoteCoreData[CoreSlotId.evaluation] = businessPage([
        course('甲课'),
        course('乙课'),
      ]);
      writes.afterSend = () {
        if (change == '撤销') active = false;
        client.remoteCoreData[CoreSlotId.evaluation] = businessPage([
          if (change != '失格') course('乙课', id: change == '同名替换' ? '另一个' : null),
        ]);
      };
      final receipt = await business.runVerified(
        const BridgeAiBusinessDecision(
          allowChoice: false,
          preferred: [],
          fields: ['batchName', 'batchName'],
          plan: BridgeAiBusinessPlan(
            operation: BridgeAiBusiness.evaluation,
            terms: ['甲课', '乙课'],
            exclude: [],
          ),
        ),
        AiBusinessInteraction(
          choose: (_) async => fail('不手选'),
          confirm: (_, _) async => fail('全权不重复确认'),
        ),
        prompt: '评教甲课和乙课',
        fullAccess: true,
        current: () async => active,
      );
      expect(writes.sizes, change == '已评移出' ? [1, 1] : [1]);
      if (active) {
        expect(receipt, contains('甲课：已完成'));
        expect(receipt, contains(change == '已评移出' ? '乙课：已完成' : '乙课：未执行'));
      }
    });
  }
  for (final (term, expected) in [
    ('倒数第 2 门', '丙'),
    ('倒数 第 二 门', '丙'),
    ('第 2 门', '乙'),
    ('最后 1 门', '丁'),
  ]) {
    test('评教按原清单方向定位：$term', () async {
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      client.remoteCoreData[CoreSlotId.evaluation] = businessPage([
        for (final t in ['甲', '乙', '丙', '丁']) course(t),
      ]);
      final window = RecordWindow();
      final cards = <AiToolCard>[];
      await AssistantRecords(store, client).request(
        const BridgeRecordQuery(
          topic: BridgeRecordTopic.evaluation,
          evidence: BridgeRecordSpan(start: 0, end: 2),
        ),
        selected: null,
        prompt: '评教',
        owner: '甲',
        valid: () async => true,
        deliver: cards.add,
        turn: window.begin('会话'),
      );
      expect(cards.single.rows, hasLength(4));
      final result = await business.runVerified(
        BridgeAiBusinessDecision(
          allowChoice: false,
          preferred: [],
          fields: ['previousRow'],
          plan: BridgeAiBusinessPlan(
            operation: BridgeAiBusiness.evaluation,
            terms: [term],
            exclude: [],
          ),
        ),
        AiBusinessInteraction(
          choose: (_) async => fail('不手选'),
          confirm: (_, _) async => fail('不再确认'),
        ),
        prompt: '评教$term',
        fullAccess: true,
        current: () async => true,
        sources: BusinessSources(previous: window.begin('会话')),
      );
      expect(writes.sent.cast<EvaluationSubmitTarget>().map((e) => e.kcdm), [
        expected,
      ], reason: result);
    });
  }
  test('明确全部评教才允许跨目标，缺项或重名拒绝整批', () async {
    final ui = AiBusinessInteraction(
      choose: (_) async => fail('不手选'),
      confirm: (_, _) async => fail('不重复确认'),
    );
    Future<String> run(
      bool delegated,
      List<String> fields,
      List<String> terms, {
      String? prompt,
    }) => business.runVerified(
      BridgeAiBusinessDecision(
        allowChoice: delegated,
        preferred: [],
        fields: fields,
        plan: BridgeAiBusinessPlan(
          operation: BridgeAiBusiness.evaluation,
          terms: terms,
          exclude: [],
        ),
      ),
      ui,
      prompt: prompt ?? '请帮我评教${terms.join('和')}',
      fullAccess: true,
      current: () async => true,
    );
    client.remoteCoreData[CoreSlotId.evaluation] = businessPage([
      course('高数'),
      course('英语'),
    ]);
    await run(true, ['batchAll'], ['高数']);
    expect(writes.sent, isEmpty, reason: '明确课程名不能充当全体委托');
    await run(true, ['batchAll'], ['高数全部']);
    expect(writes.sent, isEmpty, reason: '不能把名称和范围拼成量词');
    await run(true, ['batchAll'], ['全部'], prompt: '帮我把高数的评教全部提交');
    expect(writes.sent, isEmpty, reason: '本轮点名限制不能被量词替代');
    await run(false, ['batchAll'], ['全部']);
    await run(false, ['batchName', 'batchName'], ['高数', '英文']);
    expect(writes.sent, isEmpty);
    client.remoteCoreData[CoreSlotId.evaluation] = businessPage([
      course('高数'),
      course('高数', id: '重名'),
      course('英语'),
    ]);
    await run(false, ['batchName', 'batchName'], ['高数', '英语']);
    expect(writes.sent, isEmpty);
    client.remoteCoreData[CoreSlotId.evaluation] = businessPage([
      course('高数'),
      course('英语'),
    ]);
    await run(true, ['batchAll'], ['全部']);
    expect(writes.sent, hasLength(2));
    writes.sent.clear();
    client.remoteCoreData[CoreSlotId.evaluation] = businessPage([
      const FeatureDetail(
        title: '高数',
        presentation: EvaluationCoursePresentation(
          courseId: '已评',
          isEvaluated: true,
        ),
      ),
      course('英语'),
    ]);
    await run(true, ['batchAll'], ['全部'], prompt: '提交高数的全部评教');
    expect(writes.sent, isEmpty, reason: '已评或不具备资格的课程也不能被忽略后扩权');
  });
}
