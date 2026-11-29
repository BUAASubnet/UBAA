import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:ubaa_domain/ubaa_domain.dart';

/// 宿主提供的成绩聚合读取和首页成绩更新通知能力。
final class GradesDetailAccess {
  const GradesDetailAccess({
    this.loadAllGrades,
    this.scoreNotice,
    this.checkRoute,
    this.consumeNotice,
  });

  final GradesAggregateLoader? loadAllGrades;
  final GradeScoreNotice? scoreNotice;
  final ConnectionMode? checkRoute;
  final VoidCallback? consumeNotice;
}
