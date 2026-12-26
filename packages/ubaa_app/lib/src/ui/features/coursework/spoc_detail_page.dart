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
import '../../write_callbacks.dart'
    show SpocSubmitFilePicker, SpocSubmitStarter;
import 'assignment_content.dart' show SpocAssignmentDetailContent;
import 'spoc_files_access.dart' show SpocFilesAccess;

/// SPOC 作业详情页：直接订阅 `SpocDetailKey(assignmentId)`。
class SpocDetailPage extends StatefulWidget {
  const SpocDetailPage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    required this.assignmentId,
    this.files,
    this.onSubmit,
    this.pickFile,
    this.writeBusy = false,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final String assignmentId;
  final SpocFilesAccess? files;
  final SpocSubmitStarter? onSubmit;
  final SpocSubmitFilePicker? pickFile;
  final bool writeBusy;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<SpocDetailPage> createState() => _SpocDetailPageState();
}

class _SpocDetailPageState extends State<SpocDetailPage> {
  late ResourceSlot<ReadResult<SpocAssignmentDetail>> _slot;

  SpocDetailKey get _key => SpocDetailKey(widget.assignmentId);

  @override
  void initState() {
    super.initState();
    _slot = widget.store.dynamicSlot<ReadResult<SpocAssignmentDetail>>(_key);
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant SpocDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store) ||
        oldWidget.assignmentId != widget.assignmentId ||
        oldWidget.cacheEpoch != widget.cacheEpoch) {
      _slot = widget.store.dynamicSlot<ReadResult<SpocAssignmentDetail>>(_key);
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
          .hydrateDynamicIfEmpty<ReadResult<SpocAssignmentDetail>>(_key);
      if (!mounted) return;
    }
    await widget.store.refreshDynamicSlot<ReadResult<SpocAssignmentDetail>>(
      _key,
      userInitiated: false,
      forceRefresh: forceRefresh,
    );
  }

  Future<void> refresh() =>
      widget.store.refreshDynamicSlot<ReadResult<SpocAssignmentDetail>>(
        _key,
        userInitiated: true,
        forceRefresh: true,
      );

  @override
  Widget build(BuildContext context) => SlotVisibilityScope(
    slots: [_slot],
    child: ValueListenableBuilder<SlotState<ReadResult<SpocAssignmentDetail>>>(
      valueListenable: _slot,
      builder: (context, state, _) =>
          ResourcePageScaffold<SpocAssignmentDetail>(
            hasWriteActions: true,
            state: state,
            isEmpty: (detail) =>
                detail.assignmentId.trim().isEmpty &&
                detail.title.trim().isEmpty,
            emptyTitle: '暂无 SPOC 作业详情',
            emptyIcon: Icons.assignment_outlined,
            writeBusy: widget.writeBusy,
            onRetry: () => unawaited(refresh()),
            onRefresh: refresh,
            builder: (context, detail, writesEnabled) => ListView(
              padding: UbaaTheme.pageInsets(context, top: 8),
              children: [
                SpocAssignmentDetailContent(
                  detail: detail,
                  filesAccess: widget.files,
                  onSpocSubmitWrite: widget.onSubmit,
                  pickSpocSubmitFile: widget.pickFile,
                  canResolveWriteAction: state.canExecuteWrites,
                  writesEnabled: writesEnabled,
                ),
              ],
            ),
          ),
    ),
  );
}
