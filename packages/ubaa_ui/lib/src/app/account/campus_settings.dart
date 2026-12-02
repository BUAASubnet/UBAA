import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/feedback.dart';
import 'account_scope.dart';

class CampusSettings extends StatelessWidget {
  const CampusSettings({required this.controls, super.key});

  final AccountScopeControls controls;

  @override
  Widget build(BuildContext context) {
    final scope = controls.scope;
    final academic = scope.academic;
    final campusLabel = scope.effectiveCampus.label;
    return Card(
      child: Column(
        children: [
          for (final preference in CampusPreference.values)
            _tile(context, scope, preference),
          const Divider(height: 1),
          SettingsInfoLine(
            academic == null
                ? '当前生效：$campusLabel'
                : '当前生效：${academic.label} · $campusLabel',
          ),
        ],
      ),
    );
  }

  Widget _tile(
    BuildContext context,
    AccountScope scope,
    CampusPreference preference,
  ) {
    final selected = preference == scope.campusPreference;
    final detected = scope.detectedCampus;
    final onChanged = controls.onCampusPreferenceChanged;
    return ListTile(
      key: ValueKey<String>('campus-preference-${preference.wireName}'),
      leading: Icon(switch (preference) {
        CampusPreference.auto => Icons.auto_awesome_outlined,
        CampusPreference.beijing => Icons.location_city_outlined,
        CampusPreference.hangzhou => Icons.apartment_outlined,
      }),
      title: Text(preference.label),
      subtitle: Text(
        preference == CampusPreference.auto && detected != null
            ? '当前自动识别为${detected.label}'
            : preference.description,
      ),
      selected: selected,
      trailing: selected ? const Icon(Icons.check) : null,
      onTap: onChanged == null
          ? null
          : () async {
              try {
                await onChanged(preference);
              } on Object catch (error) {
                if (context.mounted) {
                  UbaaFeedback.showError(context, '校区偏好保存失败，请重试', error);
                }
              }
            },
    );
  }
}

class SettingsInfoLine extends StatelessWidget {
  const SettingsInfoLine(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Row(
        children: [
          Icon(Icons.info_outline, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}
