import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_slot.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../theme.dart' show UbaaTheme;
import '../../write_callbacks.dart';
import 'course_list.dart';

/// 教学评教类型化页面：直接订阅 `CoreSlotId.evaluation`，基于 `ResourcePageScaffold` 组合。
class EvaluationPage extends StatefulWidget {
  const EvaluationPage({
    super.key,
    required this.slot,
    required this.onRefresh,
    this.onEnsureLoaded,
    this.onSubmit,
    this.writeBusy = false,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceSlot<ReadResult<EvaluationCoursesResponse>> slot;
  final Future<void> Function() onRefresh;
  final Future<void> Function()? onEnsureLoaded;
  final EvaluationSubmitStarter? onSubmit;
  final bool writeBusy;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<EvaluationPage> createState() => _EvaluationPageState();
}

class _EvaluationPageState extends State<EvaluationPage> {
  String _searchText = '';

  @override
  void initState() {
    super.initState();
    widget.onRegisterRefresh?.call(widget.onRefresh);
    widget.onSyncSlotChanged?.call(widget.slot);
    if (!widget.slot.value.hasData || widget.slot.isStale(clock.now())) {
      unawaited(widget.onEnsureLoaded?.call());
    }
  }

  @override
  void didUpdateWidget(covariant EvaluationPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.slot, widget.slot)) {
      widget.onSyncSlotChanged?.call(widget.slot);
      if (!widget.slot.value.hasData || widget.slot.isStale(clock.now())) {
        unawaited(widget.onEnsureLoaded?.call());
      }
    }
    if (oldWidget.onRefresh != widget.onRefresh) {
      widget.onRegisterRefresh?.call(widget.onRefresh);
    }
  }

  @override
  void dispose() {
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  Widget _buildOverview(
    BuildContext context,
    EvaluationCoursesResponse data,
    bool complete,
  ) {
    final progress = data.progress;
    if (data.failedScopes.isNotEmpty || progress.totalCourses <= 0) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: UbaaTheme.pageInsets(context, top: 12, bottom: 0),
      child: SizedBox(
        width: double.infinity,
        child: Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('评教进度', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                if (complete)
                  Wrap(
                    spacing: 16,
                    runSpacing: 4,
                    children: [
                      Text(
                        '已评 ${progress.evaluatedCourses} / ${progress.totalCourses} 门',
                      ),
                      Text('待评 ${progress.pendingCourses} 门'),
                    ],
                  ),
                if (complete &&
                    progress.evaluatedCourses >= 0 &&
                    progress.evaluatedCourses <= progress.totalCourses)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: LinearProgressIndicator(
                      value: progress.evaluatedCourses / progress.totalCourses,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SlotVisibilityScope(
      slots: [widget.slot],
      child:
          ValueListenableBuilder<
            SlotState<ReadResult<EvaluationCoursesResponse>>
          >(
            valueListenable: widget.slot,
            builder: (context, state, _) {
              final complete = state.data?.evidence?.complete != false;
              return ResourcePageScaffold<EvaluationCoursesResponse>(
                hasWriteActions: true,
                state: state,
                isEmpty: (data) =>
                    data.courses.isEmpty && data.progress.totalCourses == 0,
                emptyTitle: '当前没有评教任务',
                emptyIcon: Icons.rate_review_outlined,
                writeBusy: widget.writeBusy,
                searchHint: '搜索课程或教师',
                searchMemoryKey: 'evaluation',
                onSearchChanged: (value) {
                  if (_searchText != value) {
                    setState(() => _searchText = value);
                  }
                },
                onRetry: () => unawaited(widget.onRefresh()),
                onRefresh: widget.onRefresh,
                overviewBuilder: (context, data) =>
                    _buildOverview(context, data, complete),
                builder: (context, data, _) => EvaluationCourseList(
                  response: data,
                  filter: _searchText,
                  canExecuteWrites: state.canExecuteWrites,
                  writeBusy: widget.writeBusy,
                  onSubmit: widget.onSubmit,
                ),
              );
            },
          ),
    );
  }
}
