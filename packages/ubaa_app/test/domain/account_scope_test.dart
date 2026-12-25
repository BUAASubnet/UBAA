import 'package:test/test.dart';
import 'package:ubaa_app/domain.dart';

void main() {
  test('自动模式优先采用识别结果，未识别时默认北京', () {
    expect(initialAccountScope.academic, isNull);
    expect(initialAccountScope.detectedCampus, isNull);
    expect(initialAccountScope.campusPreference, CampusPreference.auto);
    expect(initialAccountScope.effectiveCampus, CampusArea.beijing);
    expect(
      const AccountScope(
        campusPreference: CampusPreference.auto,
        detectedCampus: CampusArea.hangzhou,
      ).effectiveCampus,
      CampusArea.hangzhou,
    );
  });

  test('手动偏好优先，复制可单独更新或清除识别结果', () {
    const detected = AccountScope(
      campusPreference: CampusPreference.auto,
      academic: StudentKind.graduate,
      detectedCampus: CampusArea.hangzhou,
    );
    final manual = detected.copyWith(
      campusPreference: CampusPreference.beijing,
    );
    expect(manual.effectiveCampus, CampusArea.beijing);
    expect(manual.academic, StudentKind.graduate);
    expect(manual.detectedCampus, CampusArea.hangzhou);
    expect(manual, isNot(detected));
    expect(manual.copyWith(), manual);
    expect(manual.copyWith().hashCode, manual.hashCode);
    expect(manual.copyWith(clearAcademic: true).academic, isNull);
    expect(manual.copyWith(clearDetectedCampus: true).detectedCampus, isNull);
    expect(manual.copyWith(campusPreference: CampusPreference.auto), detected);
    expect(
      const AccountScope(
        campusPreference: CampusPreference.hangzhou,
        detectedCampus: CampusArea.beijing,
      ).effectiveCampus,
      CampusArea.hangzhou,
    );
  });

  for (final academic in StudentKind.values) {
    for (final campus in CampusArea.values) {
      test('${academic.label}与${campus.label}的功能矩阵', () {
        final scope = AccountScope(
          campusPreference: CampusPreference.auto,
          academic: academic,
          detectedCampus: campus,
        );
        final visible = FeatureId.values.where(
          (feature) => featureAudience(feature).matches(scope),
        );
        expect(visible, [
          for (final feature in FeatureId.values)
            if ((feature != FeatureId.cgyy || campus == CampusArea.beijing) &&
                (feature != FeatureId.hangzhouCgyy ||
                    campus == CampusArea.hangzhou) &&
                ((feature != FeatureId.bykc && feature != FeatureId.ygdk) ||
                    academic == StudentKind.undergraduate))
              feature,
        ]);
      });
    }
  }

  test('学段未识别时保守显示全部适用功能，包括博雅和阳光打卡', () {
    expect(
      featureAudience(FeatureId.bykc).matches(initialAccountScope),
      isTrue,
    );
    expect(
      featureAudience(FeatureId.ygdk).matches(initialAccountScope),
      isTrue,
    );
    expect(
      featureAudience(FeatureId.bykc).matches(
        const AccountScope(campusPreference: CampusPreference.hangzhou),
      ),
      isTrue,
    );
    expect(
      featureAudience(FeatureId.ygdk).matches(
        const AccountScope(campusPreference: CampusPreference.hangzhou),
      ),
      isTrue,
    );
  });

  test('学段未知时保留限定学段的入口，已识别后按矩阵筛选', () {
    const audience = FeatureAudience(
      campuses: {CampusArea.beijing},
      academicKinds: {StudentKind.undergraduate},
    );
    expect(audience.matches(initialAccountScope), isTrue);
    expect(
      audience.matches(
        const AccountScope(
          campusPreference: CampusPreference.auto,
          academic: StudentKind.undergraduate,
        ),
      ),
      isTrue,
    );
    expect(
      audience.matches(
        const AccountScope(
          campusPreference: CampusPreference.auto,
          academic: StudentKind.graduate,
        ),
      ),
      isFalse,
    );
    expect(
      audience.matches(
        const AccountScope(campusPreference: CampusPreference.hangzhou),
      ),
      isFalse,
    );
  });
}
