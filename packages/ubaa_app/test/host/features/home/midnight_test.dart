import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/host/session_bindings.dart';
import 'package:ubaa_app/platform.dart';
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
    await session.bootstrap(triggerStartupRevalidation: false);
    final bindings = HostSessionBindings(session: session, now: () => now);
    addTearDown(bindings.dispose);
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

  test('课程与签到时间边界触发首页重算', () async {
    var now = DateTime.utc(2026, 12, 8, 0, 59, 59); // 08:59:59 CST
    final client = FakeBridgeSessionClient();
    final session = AppSession(
      configDir: '/tmp/ubaa-test-boundary',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
      now: () => now,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final bindings = HostSessionBindings(session: session, now: () => now);
    addTearDown(bindings.dispose);

    final evidence = DataEvidence(
      accountId: 'id',
      origin: DataOrigin.online,
      fetchedAt: now,
      complete: true,
      savedForOffline: true,
      scopeDate: homeDateKey(homeCampusTime(now)),
    );
    session.store.scheduleToday.seed(
      FeatureResult.success(
        evidence: evidence,
        details: const [
          FeatureDetail(
            title: '高等数学',
            presentation: TodayCoursePresentation(
              time: '09:00-10:35',
              place: '一教',
            ),
          ),
        ],
      ),
      updatedAt: now,
    );
    bindings.onHomeVisibilityChanged(true);
    final before = bindings.homeState.value.now;
    expect(before, DateTime(2026, 12, 8, 0, 59));

    now = DateTime.utc(2026, 12, 8, 1, 0, 1); // 09:00:01 CST
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(bindings.homeState.value.now, DateTime(2026, 12, 8, 1, 0));
  });
}
