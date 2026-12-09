import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/src/session_bindings.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('跨校园午夜立即隐藏昨天课表并请求今天的数据', () async {
    var now = DateTime.utc(2026, 12, 7, 15, 59);
    final client = FakeBridgeSessionClient();
    final session = AppSession(
      configDir: '/tmp/ubaa-test-midnight',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
      now: () => now,
    );
    addTearDown(session.dispose);
    final bindings = HostSessionBindings(session: session, now: () => now);
    addTearDown(bindings.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    FeatureResult schedule(String title) => FeatureResult.success(
      details: [FeatureDetail(title: title)],
      evidence: DataEvidence(
        accountId: 'id',
        origin: DataOrigin.online,
        fetchedAt: now,
        complete: true,
        savedForOffline: true,
        scopeDate: homeDateKey(homeCampusTime(now)),
      ),
    );
    session.store.scheduleToday.seed(schedule('昨天的课程'), updatedAt: now);
    bindings.onHomeVisibilityChanged(true);
    expect(
      bindings.homeState.value.schedule.snapshot.details.single.title,
      '昨天的课程',
    );

    final pause = AsyncPause();
    client.corePauseFor = (id) => id == CoreSlotId.scheduleToday ? pause : null;
    now = now.add(const Duration(minutes: 2));
    client.remoteCoreData[CoreSlotId.scheduleToday] = schedule('今天的课程');
    bindings.onForegroundResumed();
    expect(bindings.homeState.value.schedule.snapshot.details, isEmpty);
    await pause.reached;
    pause.release();
    await session.store.refreshCoreSlot(
      CoreSlotId.scheduleToday,
      forceRefresh: false,
    );
    expect(
      bindings.homeState.value.schedule.snapshot.details.single.title,
      '今天的课程',
    );
    expect(
      client.fetchedCoreSlots.where((id) => id == CoreSlotId.scheduleToday),
      hasLength(1),
    );
  });
}
