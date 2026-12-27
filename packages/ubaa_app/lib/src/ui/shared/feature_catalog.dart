import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

/// 界面分组及其展示顺序。
enum UiDestination {
  home('首页', Icons.home_outlined, Icons.home),
  study('学习', Icons.school_outlined, Icons.school),
  agenda('日程', Icons.event_outlined, Icons.event),
  campus('校园', Icons.apartment_outlined, Icons.apartment),
  me('我的', Icons.person_outline, Icons.person),
  settings('设置', Icons.settings_outlined, Icons.settings),
  about('关于', Icons.info_outline, Icons.info);

  const UiDestination(this.label, this.icon, this.selectedIcon);
  final String label;
  final IconData icon, selectedIcon;

  static final _featuresByDestination = {
    for (final destination in values)
      destination: List<FeatureId>.unmodifiable(
        _registrations.entries
            .where((entry) => entry.value.destination == destination)
            .map((entry) => entry.key),
      ),
  };

  List<FeatureId> get features => _featuresByDestination[this]!;

  static UiDestination forFeature(FeatureId feature) =>
      uiFeatureRegistration(feature).destination;
}

final class UiFeatureRegistration {
  const UiFeatureRegistration({required this.icon, required this.destination});

  final IconData icon;
  final UiDestination destination;
}

UiFeatureRegistration uiFeatureRegistration(FeatureId feature) =>
    _registrations[feature]!;

IconData uiFeatureIcon(FeatureId feature) =>
    uiFeatureRegistration(feature).icon;

final _registrations = _validateRegistrations(const {
  FeatureId.schedule: UiFeatureRegistration(
    icon: Icons.calendar_today,
    destination: UiDestination.study,
  ),
  FeatureId.signin: UiFeatureRegistration(
    icon: Icons.how_to_reg,
    destination: UiDestination.study,
  ),
  FeatureId.spoc: UiFeatureRegistration(
    icon: Icons.assignment_turned_in,
    destination: UiDestination.study,
  ),
  FeatureId.judge: UiFeatureRegistration(
    icon: Icons.code,
    destination: UiDestination.study,
  ),
  FeatureId.bykc: UiFeatureRegistration(
    icon: Icons.school,
    destination: UiDestination.study,
  ),
  FeatureId.exam: UiFeatureRegistration(
    icon: Icons.assignment_outlined,
    destination: UiDestination.study,
  ),
  FeatureId.grades: UiFeatureRegistration(
    icon: Icons.grade,
    destination: UiDestination.study,
  ),
  FeatureId.evaluation: UiFeatureRegistration(
    icon: Icons.rate_review_outlined,
    destination: UiDestination.study,
  ),
  FeatureId.classroom: UiFeatureRegistration(
    icon: Icons.meeting_room,
    destination: UiDestination.campus,
  ),
  FeatureId.libbook: UiFeatureRegistration(
    icon: Icons.event_seat,
    destination: UiDestination.campus,
  ),
  FeatureId.cgyy: UiFeatureRegistration(
    icon: Icons.groups_outlined,
    destination: UiDestination.campus,
  ),
  FeatureId.hangzhouCgyy: UiFeatureRegistration(
    icon: Icons.stadium_outlined,
    destination: UiDestination.campus,
  ),
  FeatureId.ygdk: UiFeatureRegistration(
    icon: Icons.wb_sunny,
    destination: UiDestination.campus,
  ),
});

Map<FeatureId, UiFeatureRegistration> _validateRegistrations(
  Map<FeatureId, UiFeatureRegistration> registrations,
) {
  for (final feature in FeatureId.values) {
    if (!registrations.containsKey(feature)) {
      throw StateError('功能 ${feature.name} 缺少界面登记');
    }
  }
  return registrations;
}
