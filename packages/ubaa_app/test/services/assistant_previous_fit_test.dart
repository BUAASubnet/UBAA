import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/services/assistant_records.dart';
import 'package:ubaa_app/src/services/records/intent.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';
import 'business_fixture.dart';

void main() {
  for (final reason in ['正常', '过期', '冲突', '换号']) {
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
          turn: window.begin('本轮'),
        );
        expect(cards.single.rows.last.title, '音乐15');
        expect(cards.single.unknown, isFalse);
        if (reason == '换号') await agenda.openAccount('乙');
        backend.expired = reason == '过期';
        backend.conflict = reason == '冲突';
        final writes = HandoffWrites();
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
            previous: window.begin('本轮'),
            resources: store,
          ),
          prompt: '帮我选上第二门',
          fullAccess: true,
          current: () async => true,
        );
        if (reason == '正常') {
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
  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async => AgendaQueryResult(
    entries: [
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
    sources: [
      AgendaSource(
        feature: AgendaFeature.schedule,
        observations: [
          AgendaObservation(
            scope: AgendaCacheScope(
              route: ConnectionMode.direct,
              kind: AgendaCacheKind.scheduleWeeks,
              term: 'T',
            ),
            fetchedAt: 0,
            lastVerifiedAt: expired
                ? 0
                : clock.now().millisecondsSinceEpoch ~/ 1000,
            lastAttemptAt: 0,
            lastAttemptSucceeded: true,
            completeness: AgendaCompleteness.complete,
          ),
        ],
        missingScopes: [],
        unprojectableCount: 0,
      ),
    ],
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => fail('仅允许合成日程查询');
}
