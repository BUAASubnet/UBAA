import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_app/src/bridge/bridge_exceptions.dart';
import '../../assignments/projection.dart' show bridgeToSigninActionEligibility;
import '../../support/mapping.dart' show bridgeCountResult;
part 'home_cache_projection.dart';

FeatureResult bridgeMapSigninHome(
  List<BridgeSigninClass> items,
  FeatureQuery query,
  ConnectionMode route, {
  bool persisted = false,
}) {
  final classes = switch (query.view) {
    FeatureQueryView.summary => items,
    FeatureQueryView.signinPending =>
      items.where((item) => item.signStatus == 0).toList(growable: false),
    FeatureQueryView.signinCompleted =>
      items.where((item) => item.signStatus == 1).toList(growable: false),
    _ => throw const BackendException(UbaaErrorCode.invalidInput),
  };
  final details = classes
      .map((item) {
        final eligibility = bridgeToSigninActionEligibility(
          item.signinEligibility,
        );
        final target = item.signinTarget?.trim();
        return FeatureDetail(
          title: item.courseName,
          subtitle: '${item.classBeginTime}–${item.classEndTime}',
          presentation: SigninPresentation(
            courseId: item.courseId,
            actionTarget: persisted ? null : target,
            classBeginTime: item.classBeginTime,
            classEndTime: item.classEndTime,
            signStatus: item.signStatus,
          ),
          fields: <FeatureField>[
            FeatureField(label: '课程 ID', value: item.courseId),
            FeatureField(
              label: '上课状态',
              value: switch (item.signStatus) {
                0 => '未上课',
                1 => '已上课',
                _ => '状态未知',
              },
            ),
          ],
          actions: persisted || target == null || target.isEmpty
              ? const <FeatureAction>[]
              : <FeatureAction>[
                  SigninPerformAction(
                    scheduleId: target,
                    eligibility: eligibility,
                  ),
                ],
        );
      })
      .toList(growable: false);
  return bridgeCountResult(
    classes.length,
    switch (query.view) {
      FeatureQueryView.signinPending => '门未上课课程',
      FeatureQueryView.signinCompleted => '门已上课课程',
      _ => '门今日课程',
    },
    details: details,
    resolvedRoute: route,
  );
}
