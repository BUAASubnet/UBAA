import 'package:ubaa_app/src/bridge/features/signin/projection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('在线与缓存保留原上课状态，缺少目标时不授予操作资格', () {
    final items = [
      for (final status in [0, 1, null])
        BridgeSigninClass(
          courseId: '',
          courseName: '合成$status',
          classBeginTime: '08:00',
          classEndTime: '09:35',
          signStatus: status,
          signinEligibility: BridgeActionEligibility.unknown,
        ),
    ];
    final cached = [
      for (final item in items)
        BridgeCachedSigninClass(
          courseId: item.courseId,
          courseName: item.courseName,
          classBeginTime: item.classBeginTime,
          classEndTime: item.classEndTime,
          signStatus: item.signStatus,
        ),
    ];
    for (final result in [
      bridgeMapSigninHome(items, ConnectionMode.direct),
      bridgeMapCachedSignin(cached, ConnectionMode.direct),
    ]) {
      expect(
        result.details.map(
          (detail) => (detail.presentation! as SigninPresentation).signStatus,
        ),
        [0, 1, null],
      );
      expect(result.details.expand((detail) => detail.actions), isEmpty);
    }
  });
}
