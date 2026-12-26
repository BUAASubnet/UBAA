import '../../shared/academic_fields.dart' show AcademicInfo;
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/detail_fields.dart' show DetailField;
import 'fields.dart' show uiCourseFields;
import '../../shared/dialogs/sheet.dart';
import '../../shared/text.dart' show uiNonBlank, uiHiddenAcademicField;

class AcademicCard extends StatelessWidget {
  const AcademicCard({required this.detail, this.onNavigate});
  final FeatureDetail detail;
  final Future<void> Function(FeatureReadNavigation)? onNavigate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final presentation = detail.presentation;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(detail.title, style: theme.textTheme.titleMedium),
            if (detail.subtitle case final subtitle?
                when subtitle.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(subtitle, style: theme.textTheme.bodySmall),
              ),
            const SizedBox(height: 12),
            ...switch (presentation) {
              TodayCoursePresentation p => [
                AcademicInfo(
                  icon: Icons.schedule,
                  text: uiNonBlank(p.time) ?? '时间待定',
                ),
                AcademicInfo(
                  icon: Icons.place_outlined,
                  text: uiNonBlank(p.place) ?? '地点待公布',
                ),
              ],
              TermPresentation p => [
                if (p.selected) const Chip(label: Text('当前学期')),
              ],
              WeekPresentation p => [
                if (p.current) const Chip(label: Text('当前周')),
                Text('${p.startDate}–${p.endDate}'),
                Text('第${p.number}周'),
              ],
              ScheduleCoursePresentation p => uiCourseFields(p),
              _ => [
                for (final field in detail.fields.where(
                  (f) => !uiHiddenAcademicField(f.label),
                ))
                  DetailField(label: field.label, value: field.value),
              ],
            },
            if (detail.readNavigation case final target?
                when onNavigate != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: FilledButton.tonalIcon(
                  onPressed: () => onNavigate!(target),
                  icon: const Icon(Icons.arrow_forward),
                  label: Text(
                    presentation is TermPresentation ? '查看周次' : '查看周课表',
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 教务条目的详情底部面板。
Future<void> uiShowAcademicDetails(
  BuildContext context,
  FeatureDetail detail,
) => showUiSheet<void>(
  context,
  builder: (context) {
    final extra = [
      for (final field in detail.fields)
        if (!uiHiddenAcademicField(field.label) &&
            field.value.trim().isNotEmpty)
          UiInfoRow(
            icon: Icons.info_outline,
            text: field.value,
            label: field.label,
          ),
    ];
    return UiSheetBody(
      title: detail.title,
      subtitle: uiNonBlank(detail.subtitle),
      children: extra,
    );
  },
);
