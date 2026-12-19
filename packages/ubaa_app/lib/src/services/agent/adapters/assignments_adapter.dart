import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../presentation/course_hub.dart';
import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import 'read_error.dart';

SpocAssignmentPresentation? verifiedSpocDetail(
  FeatureResult result,
  String courseId,
  String assignmentId,
) {
  final data = result.details.singleOrNull?.presentation;
  return data is SpocAssignmentPresentation &&
          data.isDetail &&
          data.courseId == courseId &&
          data.assignmentId == assignmentId
      ? data
      : null;
}

final class AgentAssignmentsAdapter {
  AgentAssignmentsAdapter(this.store);
  final ResourceStore store;

  Future<void> _load(
    ResourceSlot<FeatureResult> slot,
    DynamicResourceKey? key,
  ) async {
    if (slot.value.hasData && !slot.isStale(store.currentTimestamp())) return;
    if (key == null) {
      await store.refreshCoreSlot(
        CoreSlotId.spocAssignments,
        userInitiated: false,
        forceRefresh: false,
      );
    } else {
      await store.refreshDynamicSlot<FeatureResult>(key, forceRefresh: false);
    }
  }

  bool _stale(ResourceSlot<FeatureResult> slot) =>
      slot.value.issue != null || slot.isStale(store.currentTimestamp());

  Future<BridgeAgentReply> assignments() async {
    const judge = JudgeSummariesKey(includeExpired: true);
    final items = <BridgeAgentAssignment>[];
    final missing = <BridgeAgentSource>[];
    var stale = false, auth = false;
    for (final source in BridgeAgentSource.values) {
      final spoc = source == BridgeAgentSource.spoc;
      final slot = spoc
          ? store.spocAssignments
          : store.dynamicSlot<FeatureResult>(judge);
      try {
        await _load(slot, spoc ? null : judge);
      } on UiError catch (error) {
        if (requiresAgentAuth(error)) rethrow;
        missing.add(source);
        continue;
      } on Exception catch (error) {
        if (!canDegradeRead(error)) rethrow;
        missing.add(source);
        continue;
      }
      final data = slot.value.data;
      if ((slot.value.issue ?? data?.error)?.action == UiErrorAction.login) {
        auth = true;
      }
      if (data == null) {
        missing.add(source);
        continue;
      }
      stale |= _stale(slot);
      var partial = data.error != null;
      for (final row in data.details) {
        final item = _assignment(row, source);
        if (item == null) {
          partial = true;
        } else {
          items.add(item);
        }
      }
      if (partial) missing.add(source);
    }
    if (auth && missing.length == 2 && items.isEmpty) {
      return _error(BridgeAgentHostError.authRequired);
    }
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.read,
      assignments: BridgeAgentAssignments(
        items: items,
        missingSources: missing,
        stale: stale,
      ),
    );
  }

  BridgeAgentAssignment? _assignment(
    FeatureDetail row,
    BridgeAgentSource source,
  ) {
    final data = row.presentation;
    final (String, String, String, String?, AssignmentSubmissionStatus) fields;
    if (data is SpocAssignmentPresentation &&
        source == BridgeAgentSource.spoc) {
      fields = (
        data.courseId,
        data.assignmentId,
        data.courseName,
        data.dueTime,
        data.status,
      );
    } else if (data is JudgeAssignmentPresentation &&
        source == BridgeAgentSource.judge) {
      fields = (
        data.courseId,
        data.assignmentId,
        data.courseName,
        data.dueTime,
        data.status,
      );
    } else {
      return null;
    }
    final (courseId, id, course, due, status) = fields;
    final date = DateTime.tryParse(due ?? '');
    if (date == null || id.isEmpty || courseId.isEmpty) return null;
    final key = courseHubAssignmentAgendaKey(
      source == BridgeAgentSource.spoc ? FeatureId.spoc : FeatureId.judge,
      row,
    );
    return BridgeAgentAssignment(
      schoolSource: key?.source,
      schoolId: key?.upstreamId,
      source: source,
      courseId: courseId,
      assignmentId: id,
      title: row.title,
      course: course,
      due: (date.isUtc ? campusDate(date) : date).toIso8601String().substring(
        0,
        19,
      ),
      status: switch (status) {
        AssignmentSubmissionStatus.submitted => BridgeAgentSubmission.submitted,
        AssignmentSubmissionStatus.partial ||
        AssignmentSubmissionStatus.unsubmitted => BridgeAgentSubmission.pending,
        AssignmentSubmissionStatus.unknown => BridgeAgentSubmission.unknown,
      },
    );
  }

  BridgeAgentReply _error(BridgeAgentHostError error) =>
      BridgeAgentReply(kind: BridgeAgentReplyKind.read, error: error);

  Future<BridgeAgentReply> detail(BridgeAgentRead read) async {
    final key = SpocDetailKey(read.assignmentId!);
    final slot = store.dynamicSlot<FeatureResult>(key);
    await _load(slot, key);
    final data = slot.value.data;
    if ((slot.value.issue ?? data?.error)?.action == UiErrorAction.login) {
      return _error(BridgeAgentHostError.authRequired);
    }
    if (data == null || data.error != null) {
      return _error(BridgeAgentHostError.unavailable);
    }
    final item = verifiedSpocDetail(data, read.courseId!, key.assignmentId);
    if (item == null) return _error(BridgeAgentHostError.staleRef);
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.read,
      detail: BridgeAgentDetail(
        body: item.contentPlainText ?? '',
        attachments: [?item.attachment?.fileName],
        stale: _stale(slot),
      ),
    );
  }
}
