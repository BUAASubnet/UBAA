import 'package:meta/meta.dart';

enum StudentKind {
  undergraduate('本科生', 'undergraduate'),
  graduate('研究生', 'graduate');

  const StudentKind(this.label, this.wireName);

  final String label;
  final String wireName;
}

enum CampusArea {
  beijing('北京校区', 'beijing'),
  hangzhou('杭州校区', 'hangzhou');

  const CampusArea(this.label, this.wireName);

  final String label;
  final String wireName;
}

enum CampusPreference {
  auto('自动识别', '根据账号资料识别校区，未识别时使用北京校区', 'auto'),
  beijing('北京校区', '手动使用北京校区', 'beijing'),
  hangzhou('杭州校区', '手动使用杭州校区', 'hangzhou');

  const CampusPreference(this.label, this.description, this.wireName);

  final String label;
  final String description;
  final String wireName;
}

@immutable
class AccountScope {
  const AccountScope({
    this.academic,
    this.detectedCampus,
    this.campusPreference = CampusPreference.auto,
  });

  static const initial = AccountScope();

  final StudentKind? academic;
  final CampusArea? detectedCampus;
  final CampusPreference campusPreference;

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

  @override
  bool operator ==(Object other) =>
      other is AccountScope &&
      other.academic == academic &&
      other.detectedCampus == detectedCampus &&
      other.campusPreference == campusPreference;

  @override
  int get hashCode => Object.hash(academic, detectedCampus, campusPreference);
}
