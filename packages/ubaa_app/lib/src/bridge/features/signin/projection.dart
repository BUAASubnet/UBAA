import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_app/src/bridge/bridge_exceptions.dart';
import '../../support/mapping.dart'
    show bridgeActionEligibility, bridgeCountResult;
part 'home_cache_projection.dart';

FeatureResult bridgeMapSigninHome(
  List<BridgeSigninClass> items,
  ConnectionMode route,
) => bridgeCountResult(
  items.length,
  '门今日课程',
  resolvedRoute: route,
  details: [
    for (final item in items)
      _signinDetail(
        item.courseName,
        SigninPresentation(
          courseId: item.courseId,
          classBeginTime: item.classBeginTime,
          classEndTime: item.classEndTime,
          signStatus: item.signStatus,
          actionTarget: item.signinTarget?.trim(),
        ),
        eligibility: bridgeActionEligibility(item.signinEligibility),
      ),
  ],
);

FeatureResult bridgeMapCachedSignin(
  List<BridgeCachedSigninClass> items,
  ConnectionMode route,
) => bridgeCountResult(
  items.length,
  '门今日课程',
  resolvedRoute: route,
  details: [
    for (final item in items)
      _signinDetail(
        item.courseName,
        SigninPresentation(
          courseId: item.courseId,
          classBeginTime: item.classBeginTime,
          classEndTime: item.classEndTime,
          signStatus: item.signStatus,
        ),
      ),
  ],
);

FeatureDetail _signinDetail(
  String title,
  SigninPresentation item, {
  ActionEligibility eligibility = ActionEligibility.unknown,
}) => FeatureDetail(
  title: title,
  subtitle: '${item.classBeginTime}–${item.classEndTime}',
  presentation: item,
  fields: [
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
  actions: [
    if (item.actionTarget case final target? when target.isNotEmpty)
      SigninPerformAction(scheduleId: target, eligibility: eligibility),
  ],
);
