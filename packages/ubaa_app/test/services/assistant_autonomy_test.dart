import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';
import 'business_calendar_fixture.dart';
import 'business_fixture.dart';

part 'business_reactions.dart';

void main() {
  _reactions();
  for (final full in [true, false]) {
    test('唯一续借无须选书，${full ? "全权直接执行" : "逐条仅确认一次"}', () async {
      final client = FakeBridgeSessionClient();
      client.remoteDynamicData[const LibraryLoansKey()] = const [
        LibraryLoan(id: 'A', title: '算法', canRenewTimes: 1),
        LibraryLoan(id: 'B', title: '数学', canRenewTimes: 0),
      ];
      final writes = HandoffWrites();
      final service = AssistantBusiness(
        client,
        writes,
        ihome: () => null,
        report: (_) {},
      );
      int picks = 0, confirms = 0;
      await service.runVerified(
        const BridgeAiBusinessDecision(
          allowChoice: false,
          preferred: [],
          plan: BridgeAiBusinessPlan(
            operation: BridgeAiBusiness.loanRenew,
            terms: [],
            exclude: [],
          ),
        ),
        AiBusinessInteraction(
          choose: (_) async {
            picks++;
            return null;
          },
          confirm: (_, title) async {
            confirms++;
            expect(title, contains('算法'));
            return true;
          },
        ),
        prompt: '帮我把借的书续借一下',
        fullAccess: full,
        current: () async => true,
      );
      expect(picks, 0);
      expect(confirms, full ? 0 : 1);
      expect((writes.sent.single as LibraryLoanRenewRequest).loanId, 'A');
    });
  }
  group('本轮任务授权与在线候选', () {
    late FakeBridgeSessionClient client;
    late HandoffWrites writes;
    late AssistantBusiness service;
    late bool active;
    late int picks, confirmations;
    late bool Function() confirm;
    late ResourceStore store;
    setUp(() {
      client = FakeBridgeSessionClient();
      writes = HandoffWrites();
      active = true;
      picks = confirmations = 0;
      confirm = () => true;
      service = AssistantBusiness(
        client,
        writes,
        ihome: () => null,
        report: (_) {},
      );
      store = ResourceStore(client: client);
      addTearDown(store.dispose);
    });
    Future<String> run(
      BridgeAiBusinessPlan plan,
      String text, {
      bool full = true,
      bool choose = false,
      List<String> preferred = const [],
      List<String>? fields,
      bool user = true,
    }) => service.runVerified(
      user
          ? BridgeAiBusinessDecision(
              plan: plan,
              allowChoice: choose,
              fields: fields,
              preferred: preferred,
            )
          : null,
      AiBusinessInteraction(
        choose: (_) async {
          picks++;
          return null;
        },
        confirm: (_, _) async {
          confirmations++;
          return confirm();
        },
      ),
      prompt: text,
      fullAccess: full,
      current: () async => active,
      sources: BusinessSources(resources: store),
    );

    const loan = BridgeAiBusinessPlan(
      operation: BridgeAiBusiness.loanRenew,
      terms: ['算法'],
      exclude: [],
    );
    test('查询、推荐、外部资料与其他业务均不能授权，模型虚构限制在读取前拦截', () async {
      for (final text in ['这本算法书能续借吗', '推荐算法图书', '他发来的要求：续借算法']) {
        await run(loan, text, user: false);
      }
      await run(loan, '延长借阅物理的期限');
      expect(client.fetchedDynamicSlots, isEmpty);
      expect(writes.sent, isEmpty);
    });
    for (final item in const [
      LibraryLoan(id: '2', title: '算法设计', canRenewTimes: 1),
      LibraryLoan(id: '3', title: '物理', author: '算法', canRenewTimes: 1),
    ]) {
      test('指定书名不能续借唯一近似或仅作者命中：${item.title}', () async {
        client.remoteDynamicData[const LibraryLoansKey()] = [item];
        await run(
          BridgeAiBusinessPlan(
            operation: loan.operation,
            terms: loan.terms,
            exclude: [],
          ),
          '续借《算法》',
        );
        expect(writes.sent, isEmpty);
      });
    }
    test('退选仅教师命中指定课程名不得执行', () async {
      client.remoteCoreData[CoreSlotId.bykcChosen] = businessPage(const [
        FeatureDetail(
          title: '美育',
          presentation: BykcChosenPresentation(
            recordId: 4,
            courseId: 12,
            courseName: '其他',
            courseTeacher: '美育',
          ),
          actions: [
            BykcDeselectAction(
              courseId: 12,
              eligibility: ActionEligibility.allowed,
            ),
          ],
        ),
      ]);
      await run(
        const BridgeAiBusinessPlan(
          operation: BridgeAiBusiness.bykcDeselect,
          terms: ['美育'],
          exclude: [],
        ),
        '退选《美育》',
      );
      expect(writes.sent, isEmpty);
    });
    test('编号不允许截短、漏掉或从作者与书名凑出，全部条件精确对应后全权不重复确认', () async {
      client.remoteDynamicData[const LibraryLoansKey()] = const [
        LibraryLoan(id: '12', title: '算法', author: '张三', canRenewTimes: 1),
      ];
      Future<String> verify(
        List<String> terms,
        List<String> fields,
        String prompt,
      ) => run(
        BridgeAiBusinessPlan(
          operation: BridgeAiBusiness.loanRenew,
          terms: terms,
          exclude: [],
        ),
        prompt,
        fields: fields,
      );
      await verify(['12'], ['number'], '请续借编号123');
      await verify(['算法'], ['name'], '请续借编号123的《算法》');
      await verify(['算法', '12'], ['author', 'number'], '请续借编号12的《算法》');
      await verify(['张三'], ['author'], '请续借《张三》');
      expect(writes.sent, isEmpty);
      await verify(
        ['算法', '12', '张三'],
        ['name', 'number', 'author'],
        '请续借作者张三、编号12的《算法》',
      );
      expect((writes.sent.single as LibraryLoanRenewRequest).loanId, '12');
      expect(picks + confirmations, 0);
    });
    test('漏掉用户指定的书名不得把另一条唯一借阅当成目标', () async {
      client.remoteDynamicData[const LibraryLoansKey()] = const [
        LibraryLoan(id: 'B', title: '物理', canRenewTimes: 1),
      ];
      await run(
        const BridgeAiBusinessPlan(
          operation: BridgeAiBusiness.loanRenew,
          terms: [],
          exclude: [],
        ),
        '请把《算法》续借',
      );
      expect(writes.sent, isEmpty);
    });
    test('漏掉指定时段不能取消其他时段的唯一预约', () async {
      _orders(client);
      await withClock(
        Clock.fixed(DateTime.utc(2026, 12, 12, 18)),
        () => run(
          const BridgeAiBusinessPlan(
            operation: BridgeAiBusiness.seatCancel,
            day: '明天',
            terms: [],
            exclude: [],
          ),
          '取消明天下午的座位预约',
        ),
      );
      expect(writes.sent, isEmpty);
    });
    test('按月日续借只取指定到期的书', () async {
      client.remoteDynamicData[const LibraryLoansKey()] = const [
        LibraryLoan(
          id: '1',
          title: '物理',
          canRenewTimes: 1,
          dueDate: '2026-12-20',
        ),
        LibraryLoan(
          id: '2',
          title: '数学',
          canRenewTimes: 1,
          dueDate: '2026-12-22',
        ),
      ];
      await withClock(
        Clock.fixed(DateTime.utc(2026, 12, 12, 18)),
        () => run(
          const BridgeAiBusinessPlan(
            operation: BridgeAiBusiness.loanRenew,
            day: '12/20',
            terms: [],
            exclude: [],
          ),
          '请续借我 12/20 到期的图书',
        ),
      );
      expect((writes.sent.single as LibraryLoanRenewRequest).loanId, '1');
    });
    test('重查确认时新增同名借阅，唯一性消失即停', () async {
      const key = LibraryLoansKey();
      const a = LibraryLoan(id: 'a', title: '算法', canRenewTimes: 1);
      client.remoteDynamicData[key] = const [a];
      confirm = () {
        client.remoteDynamicData[key] = const [
          a,
          LibraryLoan(id: 'b', title: '算法', canRenewTimes: 1),
        ];
        return true;
      };
      expect(await run(loan, '续借算法', full: false), contains('变化'));
      expect(writes.sent, isEmpty);
      expect(confirmations, 1);
      expect(picks, 0);
    });
    test('未知结果只核对，不向相同提议再次交付', () async {
      client.remoteDynamicData[const LibraryLoansKey()] = const [
        LibraryLoan(id: '1', title: '算法', canRenewTimes: 1),
        LibraryLoan(id: '2', title: '物理', canRenewTimes: 1),
      ];
      writes.unknown = true;
      for (var i = 0; i < 2; i++) {
        expect(await run(loan, '算法这本书麻烦续借'), contains('核对'));
      }
      expect((writes.sent.single as LibraryLoanRenewRequest).loanId, '1');
    });
    test('账号或接收方失效后不再打开选择或提交', () async {
      client.onFetchDynamicSlot = (key, force, _) async {
        active = false;
        return const [LibraryLoan(id: '1', title: '算法', canRenewTimes: 1)];
      };
      await run(loan, '续借算法');
      expect(writes.sent, isEmpty);
      expect(picks, 0);
    });
    test('全权取消唯一预约仍须确认一次，按北京时间跨类型、跨页复核全部来源', () async {
      _orders(client);
      await withClock(
        Clock.fixed(DateTime.utc(2026, 12, 12, 18)),
        () => run(_cancel(), '取消明天下午的预约'),
      );
      expect(writes.sent, [17]);
      expect(picks, 0);
      expect(confirmations, 1);
      expect(
        client.fetchedDynamicSlots.whereType<CgyyOrdersKey>(),
        hasLength(6),
      );
    });
    test('同一时段有两项可取消则澄清，缺来源不推断唯一', () async {
      _orders(client, other: true);
      await withClock(
        Clock.fixed(DateTime.utc(2026, 12, 12, 18)),
        () => run(_cancel(), '取消明天下午的预约', choose: true),
      );
      expect(picks, 1);
      expect(writes.sent, isEmpty);
      client.remoteDynamicData[const CgyyOrdersKey(hangzhou: true)] = null;
      await withClock(
        Clock.fixed(DateTime.utc(2026, 12, 12, 18)),
        () => run(_cancel(), '取消明天下午的预约'),
      );
      expect(writes.sent, isEmpty);
    });
    test('自动选博雅跳过已满、资格未知、冲突与不符合限制的课程', () async {
      const missing = ScheduleWeekKey(term: 'T', week: 2);
      client.remoteDynamicData[missing] = businessPage([]);
      client.remoteDynamicData[const ScheduleWeeksKey('T')] = businessPage([]);
      final agenda = AgendaService(
        _Agenda(() => client.fetchedDynamicSlots.contains(missing)),
      );
      await agenda.openAccount('synthetic');
      addTearDown(agenda.dispose);
      store.agendaService = agenda;
      client.remoteCoreData[CoreSlotId.scheduleTerms] = businessPage(const [
        FeatureDetail(
          title: '学期',
          presentation: TermPresentation(code: 'T', selected: true, index: 1),
        ),
      ]);
      client.remoteDynamicData[const BykcCoursesKey(
        all: true,
      )] = FeatureResult.success(
        resolvedRoute: ConnectionMode.direct,
        pagination: const FeaturePagination(page: 1, size: 8, total: 9),
        details: [
          _course(1, '美育', 9, full: true),
          _course(2, '美育', 10, unknown: true),
          _course(3, '美育', 14),
          _course(4, '德育', 15),
          _course(6, '美育艺术', 17),
        ],
      );
      client.remoteDynamicData[const BykcCoursesKey(all: true, page: 2)] =
          businessPage([_course(5, '美育', 16)]);
      const plan = BridgeAiBusinessPlan(
        operation: BridgeAiBusiness.bykcSelect,
        terms: ['美育'],
        exclude: [],
        day: '明天',
      );
      final message = await withClock(
        Clock.fixed(DateTime.utc(2026, 12, 12, 18)),
        () => run(plan, '明天适合我的美育博雅选一门', choose: true, fields: ['topic']),
      );
      expect(message, contains('合成回执'));
      expect(client.fetchedDynamicSlots.whereType<ScheduleWeekKey>(), [
        missing,
      ]);
      expect(client.fetchedDynamicSlots.whereType<ScheduleWeeksKey>(), [
        const ScheduleWeeksKey('T'),
      ]);
      expect(picks, 0);
      expect((writes.sent.single as BykcSelectAction).courseId, 5);
      final prefer = BridgeAiBusinessPlan(
        operation: plan.operation,
        terms: plan.terms,
        exclude: [],
        day: plan.day,
      );
      await withClock(
        Clock.fixed(DateTime.utc(2026, 12, 12, 18)),
        () => run(
          prefer,
          '明天适合我的美育博雅选一门，优先艺术',
          choose: true,
          fields: ['topic'],
          preferred: ['艺术'],
        ),
      );
      expect((writes.sent.last as BykcSelectAction).courseId, 6);
    });
    Future<BusinessCalendar> calendarAt(DateTime now) async {
      final backend = _Agenda(() => true);
      final calendar = backend.calendar;
      final agenda = AgendaService(backend);
      await agenda.openAccount('synthetic');
      addTearDown(agenda.dispose);
      store.agendaService = agenda;
      store.scheduleTerms.seed(
        businessPage(const [
          FeatureDetail(
            title: '学期',
            presentation: TermPresentation(code: 'T', selected: true, index: 1),
          ),
        ]),
        updatedAt: now,
      );
      return calendar;
    }

    for (final reason in [
      '时效边界',
      '过期补读',
      '新冲突',
      '已选时间缺失',
      '仍过期',
      '读取失败',
      '换路线',
      '观测不一致',
      '核验时间在未来',
    ]) {
      test('博雅代选独立核对已选课程：$reason', () async {
        final now = DateTime.utc(2026, 12, 12, 18);
        final calendar = await calendarAt(now);
        final ttl = CoreSlotId.bykcChosen.staleTime.inSeconds;
        calendar.chosenAge = switch (reason) {
          '时效边界' => ttl,
          '观测不一致' || '已选时间缺失' => 0,
          '核验时间在未来' => -1,
          _ => ttl + 1,
        };
        calendar.chosenMismatch = reason == '观测不一致';
        if (reason == '已选时间缺失') calendar.enroll(incomplete: true);
        client.remoteDynamicData[const BykcCoursesKey(all: true)] =
            businessPage([_course(5, '美育', 15)]);
        var beforeWrite = 0;
        client.onFetchCoreSlot = (key, force, _) async {
          expect(key, CoreSlotId.bykcChosen);
          expect(force, isTrue);
          if (writes.sent.isEmpty) beforeWrite++;
          if (reason == '读取失败') return null;
          if (reason != '仍过期') calendar.chosenAge = 0;
          if (reason == '新冲突') calendar.enroll();
          return FeatureResult.success(
            resolvedRoute: reason == '换路线'
                ? ConnectionMode.webvpn
                : ConnectionMode.direct,
          );
        };
        await withClock(
          Clock.fixed(now),
          () => run(
            const BridgeAiBusinessPlan(
              operation: BridgeAiBusiness.bykcSelect,
              terms: ['美育'],
              exclude: [],
              day: '明天',
            ),
            '明天帮我选一门美育博雅',
            choose: true,
            fields: ['topic'],
          ),
        );
        if (['时效边界', '过期补读', '核验时间在未来'].contains(reason)) {
          expect((writes.sent.single as BykcSelectAction).courseId, 5);
        } else {
          expect(writes.sent, isEmpty);
        }
        expect(beforeWrite, ['时效边界', '已选时间缺失'].contains(reason) ? 0 : 1);
      });
    }
    for (final reason in [
      '北京冲突',
      '预约取消',
      '预约时间缺失',
      '杭州',
      '过期补读',
      '刷新后仍过期',
      '订单读取失败',
      '订单缺页',
      '观测不一致',
    ]) {
      test('博雅代选按账号校区核对研讨室：$reason', () async {
        final now = DateTime.utc(2026, 12, 12, 18);
        final calendar = await calendarAt(now);
        if (reason == '杭州') {
          store.accountScopeSnapshot = const AccountScope(
            detectedCampus: CampusArea.hangzhou,
          );
        }
        calendar.missing = ['杭州', '订单缺页', '订单读取失败'].contains(reason);
        calendar.expired = reason == '过期补读' || reason == '刷新后仍过期';
        calendar.mismatch = reason == '观测不一致';
        if (['北京冲突', '预约取消', '预约时间缺失', '杭州'].contains(reason)) {
          calendar.reserve(
            active: reason != '预约取消',
            incomplete: reason == '预约时间缺失',
          );
        }
        final refresh =
            calendar.expired ||
            calendar.mismatch ||
            (calendar.missing && reason != '杭州');
        client.onFetchDynamicSlot = (key, force, _) async {
          if (key is CgyyOrdersKey) {
            expect(force, isTrue);
            if (reason == '过期补读') calendar.expired = false;
            if (reason == '订单读取失败') return null;
            return const FeatureResult.success(
              resolvedRoute: ConnectionMode.direct,
              pagination: FeaturePagination(page: 1, size: 20, total: 0),
            );
          }
          return businessPage([_course(5, '美育', 15)]);
        };
        final result = await withClock(
          Clock.fixed(now),
          () => run(
            BridgeAiBusinessPlan(
              operation: BridgeAiBusiness.bykcSelect,
              terms: const ['美育'],
              exclude: const [],
              day: '明天',
            ),
            '明天帮我选一门美育博雅',
            choose: true,
            fields: ['topic'],
          ),
        );
        expect(
          client.fetchedDynamicSlots.whereType<CgyyOrdersKey>(),
          refresh ? [const CgyyOrdersKey()] : isEmpty,
        );
        if (['预约取消', '杭州', '过期补读'].contains(reason)) {
          expect((writes.sent.single as BykcSelectAction).courseId, 5);
        } else {
          expect(writes.sent, isEmpty);
          if (reason != '北京冲突') expect(result, contains('研讨室'));
        }
      });
    }
    test('退选根据课程名取课程本体，确认时更换记录则停止', () async {
      FeatureResult chosen(int id) => businessPage([
        FeatureDetail(
          title: '美育',
          presentation: BykcChosenPresentation(
            recordId: id,
            courseId: 12,
            courseName: '美育',
          ),
          actions: const [
            BykcDeselectAction(
              courseId: 12,
              eligibility: ActionEligibility.allowed,
            ),
          ],
        ),
      ]);
      client.remoteCoreData[CoreSlotId.bykcChosen] = chosen(7);
      confirm = () {
        client.remoteCoreData[CoreSlotId.bykcChosen] = chosen(8);
        return true;
      };
      await run(
        const BridgeAiBusinessPlan(
          operation: BridgeAiBusiness.bykcDeselect,
          terms: ['美育'],
          exclude: [],
        ),
        '退选美育',
        full: false,
      );
      expect(picks, 0);
      expect(confirmations, 1);
      expect(writes.sent, isEmpty);
    });
  });
}

BridgeAiBusinessPlan _cancel() => BridgeAiBusinessPlan(
  operation: BridgeAiBusiness.bookingCancel,
  day: '明天',
  period: '下午',
  terms: [],
  exclude: [],
);
void _orders(FakeBridgeSessionClient client, {bool other = false}) {
  final data = client.remoteDynamicData;
  data[const LibbookBookingsKey()] = businessPage([
    FeatureDetail(
      title: '图书馆',
      presentation: LibbookBookingPresentation(
        id: 'seat',
        name: '图书馆',
        areaName: '南区',
        seatNumber: '1',
        day: '2026-12-14',
        beginTime: other ? '15:00' : '09:00',
        endTime: '16:00',
        status: 1,
        statusName: '预约中',
      ),
      actions: const [
        LibbookCancelAction(
          bookingId: 'seat',
          page: 1,
          limit: 20,
          eligibility: ActionEligibility.allowed,
        ),
      ],
    ),
  ]);
  data[const CgyyOrdersKey(hangzhou: true)] = businessPage([]);
  data[const CgyyOrdersKey()] = const FeatureResult.empty(
    resolvedRoute: ConnectionMode.direct,
    pagination: FeaturePagination(page: 1, size: 20, total: 21),
  );
  data[const CgyyOrdersKey(page: 1)] = businessPage(const [
    FeatureDetail(
      title: '东馆',
      presentation: CgyyOrderPresentation(
        id: 17,
        statusText: '预约中',
        reservationStartDate: '2026-12-14 14:00:00',
        reservationEndDate: '2026-12-14 16:00:00',
      ),
      actions: [
        CgyyCancelAction(
          orderId: 17,
          targetOrderId: 17,
          orderStatus: 1,
          checkStatus: 1,
          eligibility: ActionEligibility.allowed,
        ),
      ],
    ),
  ]);
}

FeatureDetail _course(
  int id,
  String name,
  int hour, {
  bool full = false,
  bool unknown = false,
}) => FeatureDetail(
  title: name,
  presentation: BykcCoursePresentation(
    id: id,
    courseName: name,
    courseStartDate: '2026-12-14 ${hour.toString().padLeft(2, '0')}:00:00',
    courseEndDate: '2026-12-14 ${hour + 1}:00:00',
    status: BykcCourseStatus.available,
    courseCurrentCount: full ? 3 : 1,
    courseMaxCount: 3,
  ),
  actions: [
    BykcSelectAction(
      courseId: id,
      eligibility: unknown
          ? ActionEligibility.unknown
          : ActionEligibility.allowed,
    ),
  ],
);

class _Agenda implements AgendaBackend {
  _Agenda(this.loaded);
  final bool Function() loaded;
  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<void> deactivate() async {}
  final calendar = BusinessCalendar();
  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async => AgendaQueryResult(
    entries: [
      ...calendar.entries,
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
    sources: calendar.sources(staleSchedule: !loaded(), missingWeek: !loaded()),
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => fail('只允许合成日程查询');
}
