import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import '../../support/mapping.dart' show bridgeCountResult;

FeatureResult bridgeMapSigninHome(
  List<SigninClass> items,
  ConnectionMode route, {
  DataEvidence? evidence,
}) => bridgeCountResult(
  items.length,
  '门今日课程',
  resolvedRoute: route,
  evidence: evidence,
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
        eligibility: item.signinEligibility,
      ),
  ],
);

FeatureResult bridgeMapCachedSignin(
  List<SigninClass> items,
  ConnectionMode route, {
  DataEvidence? evidence,
}) => bridgeCountResult(
  items.length,
  '门今日课程',
  resolvedRoute: route,
  evidence: evidence,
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
