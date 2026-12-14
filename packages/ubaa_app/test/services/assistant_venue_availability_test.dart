import 'package:ubaa_app/src/services/assistant_types.dart';
import 'package:ubaa_app/src/services/records/intent.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_records.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';

import 'business_fixture.dart' show businessPage;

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
        final cards = <AiToolCard>[];
        final state = await reader.readScope(
          RecordScope(
            hz ? BridgeRecordTopic.hangzhouVenues : BridgeRecordTopic.venues,
            day: date,
            period: period,
          ),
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
      await query('14:00-15:00,17:00-18:00', [14, 17]);
      await query('13:00-14:00,15:00-16:00,17:00-18:00', [13, 15, 17]);
      await query('14:30-16:00', [15]);
      await query('16:00-17:00', []);
      await query('14:00', [14]);
      await query('12:00..18:00', [13, 14, 15, 17]);
    });
  }
}
