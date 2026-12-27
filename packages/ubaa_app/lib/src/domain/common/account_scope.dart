import 'package:ubaa_bindings/ubaa_bindings.dart'
    show AccountScope, CampusArea, CampusPreference, StudentKind;

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show AccountScope, CampusArea, CampusPreference, StudentKind;

const AccountScope initialAccountScope = AccountScope(
  campusPreference: CampusPreference.auto,
);

extension StudentKindText on StudentKind {
  String get label => switch (this) {
    StudentKind.undergraduate => '本科生',
    StudentKind.graduate => '研究生',
  };

  String get wireName => switch (this) {
    StudentKind.undergraduate => 'undergraduate',
    StudentKind.graduate => 'graduate',
  };
}

extension CampusAreaText on CampusArea {
  String get label => switch (this) {
    CampusArea.beijing => '北京校区',
    CampusArea.hangzhou => '杭州校区',
  };

  String get wireName => switch (this) {
    CampusArea.beijing => 'beijing',
    CampusArea.hangzhou => 'hangzhou',
  };
}

extension CampusPreferenceText on CampusPreference {
  String get label => switch (this) {
    CampusPreference.auto => '自动识别',
    CampusPreference.beijing => '北京校区',
    CampusPreference.hangzhou => '杭州校区',
  };

  String get description => switch (this) {
    CampusPreference.auto => '根据账号资料识别校区，未识别时使用北京校区',
    CampusPreference.beijing => '手动使用北京校区',
    CampusPreference.hangzhou => '手动使用杭州校区',
  };

  String get wireName => switch (this) {
    CampusPreference.auto => 'auto',
    CampusPreference.beijing => 'beijing',
    CampusPreference.hangzhou => 'hangzhou',
  };
}

extension AccountScopeX on AccountScope {
  CampusArea get effectiveCampus => switch (campusPreference) {
    CampusPreference.beijing => CampusArea.beijing,
    CampusPreference.hangzhou => CampusArea.hangzhou,
    CampusPreference.auto => detectedCampus ?? CampusArea.beijing,
  };

  AccountScope copyWith({
    StudentKind? academic,
    CampusArea? detectedCampus,
    CampusPreference? campusPreference,
    bool clearAcademic = false,
    bool clearDetectedCampus = false,
  }) => AccountScope(
    academic: clearAcademic ? null : academic ?? this.academic,
    detectedCampus: clearDetectedCampus
        ? null
        : detectedCampus ?? this.detectedCampus,
    campusPreference: campusPreference ?? this.campusPreference,
  );
}
