import 'package:test/test.dart';
import 'package:ubaa_domain/src/store/slot_state.dart' as store_state;
import 'package:ubaa_domain/src/write/models.dart' as write_models;
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('关键领域对象保持 barrel 类型身份', () {
    expect(SyncActivity, same(store_state.SyncActivity));
    expect(SlotState, same(store_state.SlotState));
    expect(AppPhase, same(store_state.AppPhase));
    expect(ActionResult, same(write_models.ActionResult));
  });

  test('公开枚举与功能常量保持封闭顺序', () {
    expect(RoutePolicy.values, <RoutePolicy>[
      RoutePolicy.auto,
      RoutePolicy.direct,
      RoutePolicy.webvpn,
    ]);
    expect(FeatureId.values, hasLength(13));
    expect(FeatureId.values.first, FeatureId.schedule);
    expect(FeatureId.values.last, FeatureId.hangzhouCgyy);
    expect(UbaaErrorCode.values, hasLength(19));
    expect(UbaaErrorCode.values.first, UbaaErrorCode.invalidInput);
    expect(UbaaErrorCode.businessRejected.wireName, 'business_rejected');
    expect(UbaaErrorCode.updateRequired.wireName, 'update_required');
    expect(FeatureLoadStatus.values, <FeatureLoadStatus>[
      FeatureLoadStatus.idle,
      FeatureLoadStatus.loading,
      FeatureLoadStatus.success,
      FeatureLoadStatus.empty,
      FeatureLoadStatus.stale,
      FeatureLoadStatus.failure,
    ]);
    expect(FeatureQueryView.values, hasLength(32));
    expect(FeatureQueryView.values.first, FeatureQueryView.summary);
    expect(FeatureQueryView.values.last, FeatureQueryView.gradesOverview);
    expect(ConnectionMode.values, <ConnectionMode>[
      ConnectionMode.direct,
      ConnectionMode.webvpn,
    ]);
    expect(SyncActivity.values, <SyncActivity>[
      SyncActivity.idle,
      SyncActivity.initialLoading,
      SyncActivity.silentRevalidating,
      SyncActivity.userRefreshing,
    ]);
    expect(AppPhase.values, <AppPhase>[
      AppPhase.splash,
      AppPhase.checkingSession,
      AppPhase.login,
      AppPhase.loggingIn,
      AppPhase.home,
      AppPhase.signingOut,
    ]);

    expect(ordinaryFeatureIds, <FeatureId>[
      FeatureId.schedule,
      FeatureId.exam,
      FeatureId.grades,
      FeatureId.bykc,
      FeatureId.classroom,
      FeatureId.spoc,
      FeatureId.judge,
      FeatureId.libbook,
    ]);
    expect(advancedFeatureIds, <FeatureId>[
      FeatureId.signin,
      FeatureId.cgyy,
      FeatureId.hangzhouCgyy,
      FeatureId.ygdk,
      FeatureId.evaluation,
    ]);
  });
}
