import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../bridge/bridge_adapter.dart';
import '../../../store/resource_keys.dart';
import '../../../store/resource_store.dart';
import '../../../store/resource_slot.dart';
import '../../grade_terms.dart';
import '../../assistant_schedule.dart';
import '../../assistant_campus.dart';
import 'read_error.dart';
part 'grades.dart';
part 'boya.dart';
part 'campus_adapter.dart';
part 'file_entries.dart';

Never _changed() => throw const FormatException('无法核实当前目标或资格');

final class DomainReader {
  DomainReader(this.store, this.client, this.valid, this.owner);
  final ResourceStore store;
  final BridgeSessionClient client;
  final Future<bool> Function() valid;
  final String owner;
  bool stale = false, partial = false, force = false;
  Future<void> check() async {
    if (!await valid()) _changed();
  }

  void allow(FeatureId feature) {
    if (!featureAudience(feature).matches(store.accountScopeSnapshot))
      _changed();
  }

  void evidence(DataEvidence? info, Duration ttl) {
    if (info == null) return;
    if (info.accountId.isNotEmpty && info.accountId != owner) _changed();
    stale |= store.currentTimestamp().difference(info.fetchedAt) > ttl;
    partial |= !info.complete;
  }

  Future<void> _refresh<T>(
    ResourceSlot<T> slot,
    Future<void> Function() refresh,
  ) async {
    await check();
    if (force || !slot.value.hasData || slot.isStale(store.currentTimestamp()))
      await refresh();
    await check();
  }

  Future<T> _slot<T>(
    ResourceSlot<T> slot,
    Future<void> Function() refresh,
  ) async {
    await _refresh(slot, refresh);
    final data = slot.value.data;
    if (data == null) throw slot.value.issue ?? _changed();
    stale |= slot.value.issue != null || slot.isStale(store.currentTimestamp());
    if (data is FeatureResult) {
      evidence(data.evidence, slot.staleTime);
      if (data.error != null) {
        if (data.details.isEmpty && data.overview == null) throw data.error!;
        partial = true;
      }
    }
    return data;
  }

  Future<T> core<T>(CoreSlotId id, ResourceSlot<T> slot) => _slot(
    slot,
    () => store.refreshCoreSlot(id, userInitiated: false, forceRefresh: force),
  );
  Future<FeatureResult> feature(DynamicResourceKey key) => _slot(
    store.dynamicSlot<FeatureResult>(key),
    () => store.refreshDynamicSlot<FeatureResult>(key, forceRefresh: force),
  );
}

extension AcademicRead on DomainReader {
  Future<BridgeAcademicPage> academic(BridgeAcademicRequest request) async {
    force = request.refresh == true;
    switch (request.scope ?? _changed()) {
      case BridgeAcademicScope.courses:
        final hub = await core(CoreSlotId.courseHub, store.courseHub);
        partial |= hub.sources.values.any(
          (source) =>
              source.state != CourseHubSourceState.ready &&
              source.state != CourseHubSourceState.notApplicable,
        );
        return BridgeAcademicPage(
          courses: [
            for (final course in hub.courses)
              BridgeCourseFact(
                name: course.name,
                term: hub.termCode ?? hub.termName,
                teacher: course.teachers.isEmpty
                    ? null
                    : course.teachers.join('、'),
                credits: double.tryParse(course.credit ?? ''),
              ),
          ],
          partial: partial,
          stale: stale,
        );
      case BridgeAcademicScope.grades:
      case BridgeAcademicScope.credits:
        allow(FeatureId.grades);
        return grades(request);
      case BridgeAcademicScope.evaluations:
        allow(FeatureId.evaluation);
        final data = await core(CoreSlotId.evaluation, store.evaluation);
        return BridgeAcademicPage(
          evaluations: [
            for (final row in data.details)
              if (row.presentation case EvaluationCoursePresentation item)
                BridgeEvaluationFact(
                  course: row.title,
                  teacher: row.subtitle,
                  evaluated: item.isEvaluated,
                  target: BridgeAcademicTarget(
                    key:
                        'evaluation:${row.action<EvaluationSubmitAction>()?.target?.selectionKey ?? item.courseId}',
                    route: data.resolvedRoute?.name ?? '',
                    title: row.title,
                    courseId: item.courseId,
                    selection: row
                        .action<EvaluationSubmitAction>()
                        ?.target
                        ?.selectionKey,
                  ),
                ),
          ],
          partial: partial,
          stale: stale,
        );
      case BridgeAcademicScope.boyaAvailable:
      case BridgeAcademicScope.boyaEnrolled:
      case BridgeAcademicScope.boyaProgress:
        allow(FeatureId.bykc);
        return boya(request);
      case BridgeAcademicScope.courseMaterials:
        final entries = await spocFiles(
          BridgeFilesView.courses,
          request.folder,
        );
        return BridgeAcademicPage(
          materials: entries,
          partial: partial,
          stale: stale,
        );
    }
  }
}
