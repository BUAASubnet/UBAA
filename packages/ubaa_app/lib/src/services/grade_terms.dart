import 'package:ubaa_app/domain.dart';

import '../presentation/grades.dart'
    show combineGradesAggregateStatistics, gradeCurrentTermCode;
import '../store/resource_keys.dart';
import '../store/resource_store.dart';

/// 只用学校学期索引里的代码取成绩，保留索引顺序。
List<(String, String)> gradeTermChoices(ReadResult<List<Term>> index) => [
  for (final term in index.data)
    if (term.itemCode.trim().isNotEmpty) (term.itemCode.trim(), term.itemName),
];

/// 成绩页和本机查询共用同一组学期槽位。缺少索引时，不能认定当前学期就是全部学期。
Future<GradesAggregate?> loadUndergraduateGradeTerms(
  ResourceStore store,
  ReadResult<List<Term>>? index, {
  required bool forceRefresh,
  void Function(GradesAggregate)? onProgress,
  Future<void> Function()? checkAccess,
}) async {
  if (index == null || index.partialError != null) return null;
  final entries = gradeTermChoices(index);
  if (entries.isEmpty) return null;
  final current = gradeCurrentTermCode(index.data);
  final reads = List<GradeTermRead?>.filled(entries.length, null);
  UiError? firstError;
  GradesAggregate aggregate() {
    final termReads = [
      for (final (i, (code, name)) in entries.indexed)
        reads[i] ?? GradeTermRead(code: code, name: name),
    ];
    final combined = combineGradesAggregateStatistics(
      termReads,
      client: store.activeBridgeClient,
    );
    return GradesAggregate(
      currentTermCode: current,
      termsEvidence: index.evidence,
      error: firstError,
      undergraduateStatistics: combined.undergraduate,
      graduateStatistics: combined.graduate,
      missingGraduateStatistics: combined.missingGraduate,
      terms: termReads,
    );
  }

  if (onProgress != null) {
    var allFresh = true;
    final now = store.currentTimestamp();
    for (final (i, (code, name)) in entries.indexed) {
      final resource = store.dynamicSlot<ReadResult<GradeData>>(
        GradesTermKey(code),
      );
      final slot = resource.value;
      if (!slot.hasData || resource.isStale(now)) allFresh = false;
      if (slot.data != null) {
        reads[i] = GradeTermRead(
          code: code,
          name: name,
          result: slot.data,
          error: slot.issue,
        );
      }
    }
    if (reads.any((read) => read != null)) {
      final saved = aggregate();
      onProgress(saved);
      if (!forceRefresh && allFresh) return saved;
    }
  }

  Future<void> load(int i, String code, String name) async {
    final key = GradesTermKey(code);
    if (checkAccess != null) await checkAccess();
    await store.refreshDynamicSlot<ReadResult<GradeData>>(
      key,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    if (checkAccess != null) await checkAccess();
    final slot = store.dynamicSlot<ReadResult<GradeData>>(key).value;
    firstError ??= slot.issue ?? slot.data?.partialError;
    reads[i] = GradeTermRead(
      code: code,
      name: name,
      result: slot.data,
      error: slot.issue,
    );
    onProgress?.call(aggregate());
  }

  await Future.wait([
    for (final (i, (code, name)) in entries.indexed) load(i, code, name),
  ]);
  return aggregate();
}
