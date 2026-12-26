import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../theme.dart';
import 'assignment_content.dart' show JudgeAssignmentDetailContent;

/// 希冀作业详情页：直接订阅 `JudgeDetailKey(courseId:, assignmentId:)`。
class JudgeDetailPage extends StatefulWidget {
  const JudgeDetailPage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    required this.courseId,
    required this.assignmentId,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final String courseId;
  final String assignmentId;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<JudgeDetailPage> createState() => _JudgeDetailPageState();
}

class _JudgeDetailPageState extends State<JudgeDetailPage> {
  late ResourceSlot<ReadResult<JudgeAssignmentDetail>> _slot;

  JudgeDetailKey get _key => JudgeDetailKey(
    courseId: widget.courseId,
    assignmentId: widget.assignmentId,
  );

  @override
  void initState() {
    super.initState();
    _slot = widget.store.dynamicSlot<ReadResult<JudgeAssignmentDetail>>(_key);
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant JudgeDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store) ||
        oldWidget.courseId != widget.courseId ||
        oldWidget.assignmentId != widget.assignmentId ||
        oldWidget.cacheEpoch != widget.cacheEpoch) {
      _slot = widget.store.dynamicSlot<ReadResult<JudgeAssignmentDetail>>(_key);
      widget.onSyncSlotChanged?.call(_slot);
      unawaited(
        _ensureLoaded(forceRefresh: oldWidget.cacheEpoch != widget.cacheEpoch),
      );
    }
    if (oldWidget.onRegisterRefresh != widget.onRegisterRefresh) {
      widget.onRegisterRefresh?.call(refresh);
    }
  }

  @override
  void dispose() {
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  Future<void> _ensureLoaded({bool forceRefresh = false}) async {
    if (!forceRefresh && _slot.value.hasData && !_slot.isStale(clock.now())) {
      return;
    }
    if (!forceRefresh && !_slot.value.hasData) {
      await widget.store
          .hydrateDynamicIfEmpty<ReadResult<JudgeAssignmentDetail>>(_key);
      if (!mounted) return;
    }
    await widget.store.refreshDynamicSlot<ReadResult<JudgeAssignmentDetail>>(
      _key,
      userInitiated: false,
      forceRefresh: forceRefresh,
    );
  }

  Future<void> refresh() =>
      widget.store.refreshDynamicSlot<ReadResult<JudgeAssignmentDetail>>(
        _key,
        userInitiated: true,
        forceRefresh: true,
      );

  @override
  Widget build(BuildContext context) => SlotVisibilityScope(
    slots: [_slot],
    child: ValueListenableBuilder<SlotState<ReadResult<JudgeAssignmentDetail>>>(
      valueListenable: _slot,
      builder: (context, state, _) =>
          ResourcePageScaffold<JudgeAssignmentDetail>(
            state: state,
            isEmpty: (detail) =>
                detail.assignmentId.trim().isEmpty &&
                detail.title.trim().isEmpty,
            emptyTitle: '暂无希冀作业详情',
            emptyIcon: Icons.code_outlined,
            onRetry: () => unawaited(refresh()),
            onRefresh: refresh,
            builder: (context, detail, _) => LayoutBuilder(
              builder: (context, constraints) => ListView(
                padding: UbaaTheme.pageInsets(context, top: 8),
                children: [
                  JudgeAssignmentDetailContent(
                    detail: detail,
                    wide: constraints.maxWidth >= 740,
                  ),
                ],
              ),
            ),
          ),
    ),
  );
}
