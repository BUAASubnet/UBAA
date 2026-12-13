import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_records.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';

import 'assistant_batch_test.dart' show date, day, site, slot;
import 'business_fixture.dart' show businessPage;

void main() {
  for (final hz in [false, true]) {
    test('${hz ? '杭州' : '北京'}场馆只列出查询范围内的实际可约时段，不合并空档', () async {
      final client = FakeBridgeSessionClient();
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      if (hz) {
        store.accountScopeSnapshot = const AccountScope(
          detectedCampus: CampusArea.hangzhou,
        );
      }
      final reader = AssistantRecords(store, client);
      client.remoteDynamicData[CgyySitesKey(hangzhou: hz)] = businessPage([
        const FeatureDetail(title: '场馆', presentation: site),
      ]);
      client.remoteDynamicData[CgyyDayKey(
        siteId: 1,
        date: date,
        hangzhou: hz,
      )] = day([
        for (final hour in [13, 14, 15, 17]) slot(hour),
      ]);
      Future<void> query(String period, List<int> expected) async {
        final prompt = '$date $period';
        final cards = <AiToolCard>[];
        final state = await reader.request(
          BridgeRecordQuery(
            topic: hz
                ? BridgeRecordTopic.hangzhouVenues
                : BridgeRecordTopic.venues,
            evidence: BridgeRecordSpan(start: 0, end: prompt.length),
            day: const BridgeRecordSpan(start: 0, end: 10),
            period: BridgeRecordSpan(start: 11, end: prompt.length),
          ),
          selected: null,
          prompt: prompt,
          owner: '甲',
          valid: () async => true,
          deliver: cards.add,
        );
        expect(
          state,
          expected.isEmpty ? BridgeRecordState.empty : BridgeRecordState.shown,
          reason: period,
        );
        final rows = cards.single.rows;
        expect(rows, hasLength(expected.length));
        for (final (index, hour) in expected.indexed) {
          expect(rows[index].timing, contains('$hour:00 · ${hour + 1}:00'));
        }
      }

      await query('14:00-16:00', [14, 15]);
      await query('14:00-15:00、17:00-18:00', [14, 17]);
      await query('13:00-14:00 和 15:00-16:00 和 17:00-18:00', [13, 15, 17]);
      await query('14:30-16:00', [15]);
      await query('16:00-17:00', []);
      await query('14:00', [14]);
      await query('下午', [13, 14, 15, 17]);
    });
  }
}
