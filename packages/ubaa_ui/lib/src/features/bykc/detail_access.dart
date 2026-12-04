import 'package:flutter/foundation.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../write_callbacks.dart' show BykcSignStarter;
import 'agenda_conflicts.dart';

/// 博雅详情所需的筛选、所选记录和写入能力。
final class BykcDetailAccess {
  const BykcDetailAccess({
    this.filters = const BykcCourseFilters.defaults(),
    this.onFiltersChanged,
    this.filterError,
    this.agenda,
    this.chosenDetail = false,
    this.listCourse,
    this.pendingCourseId,
    this.openChosen,
    this.write,
    this.sign,
  });

  final BykcCourseFilters filters;
  final ValueChanged<BykcCourseFilters>? onFiltersChanged;
  final String? filterError;
  final BykcAgendaContext? agenda;
  final bool chosenDetail;
  final BykcCoursePresentation? listCourse;
  final int? pendingCourseId;
  final ValueChanged<FeatureDetail>? openChosen;
  final BykcCourseWrite? write;
  final BykcSignStarter? sign;
}
