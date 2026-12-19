import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/features/bykc/projection.dart';
import 'package:ubaa_app/src/bridge/support/mapping.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('博雅上下课的资格与签到点分开投影，配置缺失、空或部分无效时均不可办理', () {
    const valid = BridgeBykcSignPoint(lat: 1, lng: 2, radius: 10);
    for (final (points, allowed) in <(List<BridgeBykcSignPoint>?, bool)>[
      (null, false),
      ([], false),
      ([valid, const BridgeBykcSignPoint(lat: 1, lng: 2, radius: 0)], false),
      ([const BridgeBykcSignPoint(lat: 91, lng: 2, radius: 1)], false),
      ([const BridgeBykcSignPoint(lat: 1, lng: double.nan, radius: 1)], false),
      ([valid], true),
    ]) {
      final detail = bridgeProjectBykcChosen([
        BridgeBykcChosenCourse(
          id: 12,
          courseId: 6,
          courseName: '音乐',
          coursePosition: '合成教室',
          signEligibility: BridgeActionEligibility.allowed,
          signOutEligibility: BridgeActionEligibility.allowed,
          deselectEligibility: BridgeActionEligibility.allowed,
          signConfig: points == null
              ? null
              : BridgeBykcSignConfig(signPoints: points),
        ),
      ], ConnectionMode.direct).details.single;
      final course = detail.presentation! as BykcChosenPresentation;
      expect(
        course.hasSignPoints,
        points == null ? isNull : allowed,
        reason: '无效配置不能显示自主上课',
      );
      expect(course.signPointCount, points?.length);
      final actions = detail.actions.whereType<BykcSignAction>();
      expect(actions.map((a) => a.kind), BykcSignKind.values);
      for (final action in actions) {
        expect(action.eligibility, ActionEligibility.allowed);
        expect(action.requiresCoordinates, !allowed);
        expect(action.canSubmit, allowed);
      }
      expect(
        detail.action<BykcDeselectAction>()!.eligibility,
        ActionEligibility.allowed,
      );
      final fields = {for (final f in detail.fields) f.label: f.value};
      expect(fields['地点'], '合成教室');
      expect(fields['位置要求'], allowed ? '指定位置（1 处）' : contains('签到点'));
      expect(fields.values.join(), isNot(contains('获取当前位置')));
      expect(fields['可上课'], allowed ? '是' : '否');
      expect(fields['可下课'], allowed ? '是' : '否');
    }
  });

  test('图书馆非预约时段错误保留业务不可用类型', () {
    expect(
      bridgeErrorCode('business_unavailable'),
      UbaaErrorCode.businessUnavailable,
    );
    expect(
      bridgeErrorCode('businessUnavailable'),
      UbaaErrorCode.businessUnavailable,
    );
  });

  test('博雅缓存只展示签到时段，不恢复位置和操作资格', () {
    final detail = bridgeProjectCachedBykcChosen(const [
      BridgeCachedBykcChosenCourse(
        id: 12,
        courseId: 6,
        courseName: '音乐',
        signWindow: BridgeCachedBykcSignWindow(
          signStartDate: '08:00',
          hasPoints: true,
        ),
      ),
    ], ConnectionMode.webvpn).details.single;
    final course = detail.presentation! as BykcChosenPresentation;
    expect(course.signStartDate, '08:00');
    expect(course.signPointCount, isNull);
    expect(detail.actions, hasLength(3));
    expect(
      detail.actions.map((action) => action.eligibility),
      everyElement(ActionEligibility.unknown),
    );
    expect(
      detail.actions.whereType<BykcSignAction>().any(
        (action) => action.canSubmit,
      ),
      isFalse,
    );
  });
}
