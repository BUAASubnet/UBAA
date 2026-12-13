import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/services/assistant_records.dart';
import 'package:ubaa_app/src/services/records/intent.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';
import 'business_calendar_fixture.dart';
import 'business_fixture.dart';

void main() {
  for (final reason in [
    '正常',
    '过期',
    '冲突',
    '换号',
    '北京冲突',
    '预约取消',
    '预约时间缺失',
    '杭州',
    '观测不一致',
    '订单缺页',
    '过期补读',
    '补读后仍旧',
    '上一轮许可',
    '首次推荐补读',
    '补读换路线',
    '补读时换号',
    '已选首次补读',
    '已选补读冲突',
    '已选无本轮许可',
    '已选刷新后仍旧',
    '已选补读换路线',
    '已选补读失败',
    '已选刷新无返回',
    '已选补读时换号',
    '已选补读成功',
  ]) {
    test('按资格推荐后选第二门，重新核对同一人的可用日程：$reason', () async {
      final now = DateTime.utc(2026, 12, 12, 18);
      final client = FakeBridgeSessionClient();
      final store = ResourceStore(client: client, now: () => now);
      addTearDown(store.dispose);
      final backend = _Agenda();
      final agenda = AgendaService(backend);
      addTearDown(agenda.dispose);
      await agenda.openAccount('甲');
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
      client.remoteDynamicData[const BykcCoursesKey(all: true)] = businessPage([
        for (final h in [14, 15])
          FeatureDetail(
            title: '音乐$h',
            presentation: BykcCoursePresentation(
              id: h,
              courseName: '音乐$h',
              courseStartDate: '2026-12-14 $h:00:00',
              courseEndDate: '2026-12-14 ${h + 1}:00:00',
              courseCurrentCount: h,
              courseMaxCount: 20,
              status: BykcCourseStatus.available,
            ),
            actions: [
              BykcSelectAction(
                courseId: h,
                eligibility: ActionEligibility.allowed,
              ),
            ],
          ),
      ]);
      final window = RecordWindow();
      final refresh = [
        '过期补读',
        '补读后仍旧',
        '首次推荐补读',
        '补读换路线',
        '补读时换号',
      ].contains(reason);
      backend.calendar.expired = reason == '首次推荐补读';
      if (refresh) {
        client.onFetchDynamicSlot = (key, force, _) async {
          if (key is CgyyOrdersKey) {
            expect(force, isTrue);
            if (reason != '补读后仍旧') backend.calendar.expired = false;
            if (reason == '补读时换号') await agenda.openAccount('乙');
            return FeatureResult.success(
              resolvedRoute: reason == '补读换路线'
                  ? ConnectionMode.webvpn
                  : ConnectionMode.direct,
              pagination: const FeaturePagination(page: 1, size: 20, total: 0),
            );
          }
          return client.remoteDynamicData[key];
        };
      }
      final writes = HandoffWrites();
      final chosen = reason.startsWith('已选');
      final first = reason == '已选首次补读';
      final refreshChosen = chosen && reason != '已选无本轮许可';
      final age = CoreSlotId.bykcChosen.staleTime.inSeconds + 1;
      if (first) backend.calendar.chosenAge = age;
      var chosenReads = 0;
      if (reason == '已选刷新无返回') {
        store.bykcChosen.seed(businessPage(const []), updatedAt: now);
      }
      if (chosen) {
        client.onFetchCoreSlot = (key, force, _) async {
          expect(key, CoreSlotId.bykcChosen);
          expect(force, isTrue);
          if (writes.sent.isEmpty) chosenReads++;
          if (reason == '已选补读失败') return null;
          if (reason != '已选刷新后仍旧') backend.calendar.chosenAge = 0;
          // 日程缓存被其他入口更新，不能替代本轮在指定路线上的有效响应。
          if (reason == '已选刷新无返回') return null;
          if (reason == '已选补读时换号') await agenda.openAccount('乙');
          if (reason == '已选补读冲突') backend.calendar.enroll();
          return FeatureResult.success(
            resolvedRoute: reason == '已选补读换路线'
                ? ConnectionMode.webvpn
                : ConnectionMode.direct,
          );
        };
      }
      final cards = <AiToolCard>[];
      await withClock(Clock.fixed(now), () async {
        await AssistantRecords(store, client).request(
          const BridgeRecordQuery(
            topic: BridgeRecordTopic.boyaFit,
            evidence: BridgeRecordSpan(start: 0, end: 4),
          ),
          selected: null,
          prompt: '推荐博雅',
          owner: '甲',
          valid: () async => true,
          deliver: cards.add,
          turn: window.begin(
            '本轮',
            calendarAccess:
                first ||
                reason == '已选无本轮许可' ||
                reason == '上一轮许可' ||
                reason == '首次推荐补读',
          ),
        );
        expect(cards.single.rows.last.title, '音乐15');
        expect(cards.single.unknown, isFalse);
        if (reason == '换号') await agenda.openAccount('乙');
        if (reason == '杭州') {
          store.accountScopeSnapshot = const AccountScope(
            detectedCampus: CampusArea.hangzhou,
          );
          backend.calendar.missing = true;
        }
        if (['北京冲突', '预约取消', '预约时间缺失', '杭州'].contains(reason)) {
          backend.calendar.reserve(
            active: reason != '预约取消',
            incomplete: reason == '预约时间缺失',
          );
        }
        if (reason == '观测不一致') backend.calendar.mismatch = true;
        if (reason == '订单缺页') backend.calendar.missing = true;
        backend.calendar.expired = [
          '过期补读',
          '补读后仍旧',
          '上一轮许可',
          '补读换路线',
          '补读时换号',
        ].contains(reason);
        backend.expired = reason == '过期';
        backend.conflict = reason == '冲突';
        if (chosen && !first) backend.calendar.chosenAge = age;
        await AssistantBusiness(
          client,
          writes,
          ihome: () => null,
          report: (_) {},
        ).runVerified(
          const BridgeAiBusinessDecision(
            allowChoice: false,
            preferred: [],
            fields: ['previousRow'],
            plan: BridgeAiBusinessPlan(
              operation: BridgeAiBusiness.bykcSelect,
              terms: ['第二门'],
              exclude: [],
            ),
          ),
          AiBusinessInteraction(
            choose: (_) async => fail('不能换目标'),
            confirm: (_, _) async => fail('全权无需确认'),
          ),
          sources: BusinessSources(
            previous: window.begin(
              '本轮',
              calendarAccess:
                  refreshChosen && !first || refresh && reason != '首次推荐补读',
            ),
            resources: store,
          ),
          prompt: '帮我选上第二门',
          fullAccess: true,
          current: () async => true,
        );
        expect(
          client.fetchedDynamicSlots.whereType<CgyyOrdersKey>(),
          refresh ? [const CgyyOrdersKey()] : isEmpty,
        );
        expect(chosenReads, refreshChosen ? 1 : 0);
        if (first ||
            reason == '已选补读成功' ||
            reason == '正常' ||
            ['预约取消', '杭州', '过期补读', '首次推荐补读'].contains(reason)) {
          expect((writes.sent.single as BykcSelectAction).courseId, 15);
        } else {
          expect(writes.sent, isEmpty);
        }
      });
    });
  }
}

class _Agenda implements AgendaBackend {
  bool expired = false, conflict = false;
  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<void> deactivate() async {}
  final calendar = BusinessCalendar();
  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async => AgendaQueryResult(
    entries: [
      ...calendar.entries,
      if (conflict)
        AgendaEntry(
          timing: AgendaTiming(
            kind: AgendaTimingKind.period,
            start: agendaTime(DateTime.utc(2026, 12, 14, 15)),
            end: agendaTime(DateTime.utc(2026, 12, 14, 16)),
          ),
          soon: false,
          completed: false,
          hidden: false,
        ),
    ],
    sources: calendar.sources(staleSchedule: expired),
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => fail('仅允许合成日程查询');
}
