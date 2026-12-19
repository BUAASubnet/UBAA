import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/features/academic/graduate_projection.dart'
    show undergraduateStatistics;
import '../presentation/grades.dart' show gradeCurrentTermCode;
import '../store/resource_keys.dart';
import '../store/resource_store.dart';

/// 只用学校学期索引里的代码取成绩，保留索引顺序。
List<(String, String)> gradeTermChoices(FeatureResult index) => [
  for (final detail in index.details)
    if (detail.presentation case TermPresentation(
      :final code,
    ) when code.trim().isNotEmpty)
      (code.trim(), detail.title),
];

/// 成绩页和本机查询共用同一组学期槽位。缺少索引时，不能认定当前学期就是全部学期。
Future<GradesAggregate?> loadUndergraduateGradeTerms(
  ResourceStore store,
  FeatureResult? index, {
  required bool forceRefresh,
  void Function(GradesAggregate)? onProgress,
  Future<void> Function()? checkAccess,
}) async {
  if (index == null || index.error != null) return null;
  final entries = gradeTermChoices(index);
  if (entries.isEmpty) return null;
  final current = gradeCurrentTermCode(index.details);
  final reads = List<GradeTermRead?>.filled(entries.length, null);
  UiError? firstError;
  GradesAggregate aggregate() => GradesAggregate(
    currentTermCode: current,
    coreStatistics: reads.any((read) => read?.overview?.calculated != null)
        ? undergraduateStatistics(
            reads.expand(
              (read) => read?.overview?.grades ?? const <GradeRecord>[],
            ),
          )
        : null,
    termsEvidence: index.evidence,
    error: firstError,
    terms: [
      for (final (i, (code, name)) in entries.indexed)
        reads[i] ??
            GradeTermRead(
              code: code,
              name: name,
              result: const FeatureResult.empty(),
            ),
    ],
  );

  if (onProgress != null) {
    for (final (i, (code, name)) in entries.indexed) {
      final cached = store
          .dynamicSlot<FeatureResult>(GradesTermKey(code))
          .value
          .data;
      if (cached != null) {
        reads[i] = GradeTermRead(code: code, name: name, result: cached);
      }
    }
    if (reads.any((read) => read != null)) {
      final saved = aggregate();
      onProgress(saved);
      if (!forceRefresh && reads.every((read) => read != null)) return saved;
    }
  }

  Future<void> load(int i, String code, String name) async {
    final key = GradesTermKey(code);
    if (checkAccess != null) await checkAccess();
    await store.refreshDynamicSlot<FeatureResult>(
      key,
      userInitiated: true,
      forceRefresh: forceRefresh,
    );
    if (checkAccess != null) await checkAccess();
    final slot = store.dynamicSlot<FeatureResult>(key).value;
    firstError ??= slot.issue ?? slot.data?.error;
    reads[i] = GradeTermRead(
      code: code,
      name: name,
      result:
          slot.data ??
          (slot.issue != null
              ? FeatureResult.failure(slot.issue!)
              : const FeatureResult.empty()),
    );
    onProgress?.call(aggregate());
  }

  await Future.wait([
    for (final (i, (code, name)) in entries.indexed) load(i, code, name),
  ]);
  return aggregate();
}
