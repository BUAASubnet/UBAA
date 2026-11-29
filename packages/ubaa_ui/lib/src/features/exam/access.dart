import 'package:ubaa_domain/ubaa_domain.dart';

/// 宿主提供的考试学期读取能力。
final class ExamDetailAccess {
  const ExamDetailAccess({this.loadTerms});

  final Future<FeatureResult> Function(bool forceRefresh)? loadTerms;
}
