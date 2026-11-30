import 'package:flutter/foundation.dart' show ValueChanged;
import 'package:ubaa_domain/ubaa_domain.dart';

/// 宿主提供的课表读取和整学期导入能力。
final class ScheduleDetailAccess {
  const ScheduleDetailAccess({
    this.loadTerms,
    this.loadWeeks,
    this.imports = const {},
    this.onSave,
    this.onCancelImport,
  });

  final Future<FeatureResult> Function(bool forceRefresh)? loadTerms;
  final Future<FeatureResult> Function(String term, bool forceRefresh)?
  loadWeeks;
  final Map<String, ScheduleImportState> imports;
  final Future<void> Function(String)? onSave;
  final ValueChanged<String>? onCancelImport;
}
