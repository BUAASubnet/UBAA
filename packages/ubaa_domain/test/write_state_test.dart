import 'package:test/test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('SlotState 默认处于空闲且无数据', () {
    const state = SlotState<String>.initial();

    expect(state.data, isNull);
    expect(state.activity, SyncActivity.idle);
    expect(state.issue, isNull);
    expect(state.updatedAt, isNull);
    expect(state.stale, isFalse);
    expect(state.hasData, isFalse);
    expect(state.isBusy, isFalse);
    expect(state.isInitialLoading, isFalse);
    expect(state.showsSpinner, isFalse);
  });

  test('SyncActivity 控制界面转圈标记且静默重验不转圈', () {
    const expectations = <(SyncActivity, bool, bool)>[
      (SyncActivity.idle, false, false),
      (SyncActivity.initialLoading, true, true),
      (SyncActivity.silentRevalidating, true, false),
      (SyncActivity.userRefreshing, true, true),
    ];

    for (final (activity, busy, spinner) in expectations) {
      final state = SlotState<String>(data: 'cached', activity: activity);
      expect(state.isBusy, busy, reason: activity.name);
      expect(state.showsSpinner, spinner, reason: activity.name);
      expect(state.isInitialLoading, isFalse, reason: activity.name);
    }

    const emptyLoading = SlotState<String>(
      activity: SyncActivity.initialLoading,
    );
    expect(emptyLoading.isInitialLoading, isTrue);
    expect(emptyLoading.showsSpinner, isTrue);
  });

  test('SlotState 结构相等性支持列表比较与 copyWith 清理', () {
    final now = DateTime.utc(2026, 12, 6, 12);
    final a = SlotState<List<String>>(
      data: const ['a', 'b'],
      activity: SyncActivity.idle,
      issue: _error,
      updatedAt: now,
      stale: true,
    );
    final b = SlotState<List<String>>(
      data: List<String>.of(['a', 'b']),
      activity: SyncActivity.idle,
      issue: _error,
      updatedAt: now,
      stale: true,
    );

    expect(a, equals(b));
    expect(a.hashCode, equals(b.hashCode));

    final cleared = a.copyWith(clearIssue: true, stale: false);
    expect(cleared.issue, isNull);
    expect(cleared.stale, isFalse);
    expect(cleared.data, equals(const ['a', 'b']));
  });

  test('直接写结果保留成功状态、消息与安全收据', () {
    const result = ActionResult(
      operation: WriteOperation.cgyySubmitReservation,
      success: true,
      message: '提交完成',
      resolvedRoute: ConnectionMode.direct,
      cgyyReceipt: CgyyReservationReceipt(orderId: 42),
    );

    expect(result.operation, WriteOperation.cgyySubmitReservation);
    expect(result.success, isTrue);
    expect(result.message, '提交完成');
    expect(result.resolvedRoute, ConnectionMode.direct);
    expect(result.cgyyReceipt?.orderId, 42);
  });
}

const _error = UiError(
  code: UbaaErrorCode.networkError,
  title: '网络异常',
  message: '请检查网络连接',
);
