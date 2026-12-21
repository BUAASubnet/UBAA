import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/src/session_bindings_campus.dart'
    show applyFeatureViewFilter;

void main() {
  test('签到分组只筛选当前快照，未知状态保留在总览', () {
    final snapshot = FeatureSnapshot(
      feature: FeatureId.signin,
      status: FeatureLoadStatus.success,
      details: [
        for (final status in [0, 1, null])
          FeatureDetail(
            title: '合成$status',
            presentation: SigninPresentation(
              courseId: 'course',
              classBeginTime: '08:00',
              classEndTime: '09:35',
              signStatus: status,
            ),
          ),
      ],
    );
    for (final (view, expected) in [
      (FeatureQueryView.summary, ['合成0', '合成1', '合成null']),
      (FeatureQueryView.signinPending, ['合成0']),
      (FeatureQueryView.signinCompleted, ['合成1']),
    ]) {
      final filtered = applyFeatureViewFilter(
        snapshot,
        FeatureQuery(view: view),
      );
      expect(filtered.details.map((detail) => detail.title), expected);
    }
  });
}
