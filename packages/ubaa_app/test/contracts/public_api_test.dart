// 公共 API 编译期合同测试（v2 轻量原生状态架构）。
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('核心状态层与 Bridge 边界可从公共入口导入并组合使用', () {
    const int current = supportedBridgeContractVersion;
    expect(isCurrentBridgeContractVersion(current), isTrue);
    expect(isCurrentBridgeContractVersion(current - 1), isFalse);
    expect(isCurrentBridgeContractVersion(current + 1), isFalse);

    final store = ResourceStore();
    expect(store.scheduleToday.value, const SlotState<FeatureResult>.initial());
    expect(store.homeTodos.value, const SlotState<List<HomeTodo>>.initial());

    final derived = ComputedListenable.combine2(
      store.scheduleToday,
      store.homeTodos,
      (a, b) => (a.data?.details.length ?? 0) + (b.data?.length ?? 0),
    );
    expect(derived.value, 0);
    derived.dispose();
    store.dispose();
  });

  test('AppSession 暴露核心信号量并保持契约类型稳定', () {
    final session = AppSession(configDir: '/tmp/ubaa-public-api');
    addTearDown(session.dispose);

    final ValueListenable<AppPhase> phase = session.phase;
    final ValueListenable<UserSummary?> user = session.user;
    final ValueListenable<bool> offline = session.offline;
    final ValueListenable<String?> needsInteraction = session.needsInteraction;
    final ValueListenable<UiError?> error = session.error;
    final ValueListenable<AccountScope> scope = session.accountScope;
    final ResourceStore store = session.store;

    expect(phase.value, AppPhase.splash);
    expect(user.value, isNull);
    expect(offline.value, isFalse);
    expect(needsInteraction.value, isNull);
    expect(error.value, isNull);
    expect(scope.value, AccountScope.initial);
    expect(store.activeDynamicSlotCount, 0);
  });

  test('BridgeSessionClient 暴露 classroom 与 spocFiles 能力且新动态键可见', () {
    ClassroomService? readClassroom(BridgeSessionClient client) =>
        client.classroom;
    SpocFilesService? readSpocFiles(BridgeSessionClient client) =>
        client.spocFiles;

    expect(readClassroom, isNotNull);
    expect(readSpocFiles, isNotNull);
    expect(const CgyyOrdersKey(page: 1), const CgyyOrdersKey(page: 1));
    expect(
      const ScheduleWeeksKey('2025-2026-2'),
      const ScheduleWeeksKey('2025-2026-2'),
    );
  });
}
