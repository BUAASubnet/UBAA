import 'package:test/test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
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
}
