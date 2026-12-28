import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_slot.dart';
import '../../common/feedback_notice.dart' show UbaaTopFeedbackHost;
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../common/tag.dart';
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
    this.submitProgress,
    this.writeBusy = false,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceSlot<ReadResult<EvaluationCoursesResponse>> slot;
  final Future<void> Function() onRefresh;
  final Future<void> Function()? onEnsureLoaded;
  final EvaluationSubmitStarter? onSubmit;
  final ValueListenable<EvaluationSubmitProgress?>? submitProgress;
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

  Widget? _buildOverview(
    BuildContext context,
    EvaluationCoursesResponse data,
    bool complete,
    bool canExecuteWrites,
  ) {
    final progress = data.progress;
    if (!complete ||
        data.failedScopes.isNotEmpty ||
        progress.totalCourses <= 0) {
      return null;
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ratio = (progress.evaluatedCourses / progress.totalCourses).clamp(
      0.0,
      1.0,
    );
    final percent = (ratio * 100).round();
    final allDone = progress.pendingCourses <= 0;
    final successColor = UbaaTheme.success(colors);
    return SizedBox(
      width: double.infinity,
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '评教进度',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          allDone
                              ? '共 ${progress.totalCourses} 门课程，已全部完成评教'
                              : '已评 ${progress.evaluatedCourses} / ${progress.totalCourses} 门 · 待评 ${progress.pendingCourses} 门',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  UiTag(
                    allDone ? '全部完成' : '$percent%',
                    icon: allDone ? Icons.check_circle_outline : null,
                    tone: allDone ? UiTagTone.neutral : UiTagTone.primary,
                    color: allDone ? successColor : null,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: ratio,
                  minHeight: 6,
                  color: allDone ? successColor : colors.primary,
                  backgroundColor: colors.surfaceContainerHighest,
                ),
              ),
              if (!allDone && canExecuteWrites && widget.onSubmit != null) ...[
                const SizedBox(height: 10),
                Text(
                  '可直接点击下方“一键评教”按默认好评方案提交，或先勾选指定课程。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return UbaaTopFeedbackHost(
      child: SlotVisibilityScope(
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
                  builder: (context, data, _) => EvaluationCourseList(
                    response: data,
                    filter: _searchText,
                    header: _buildOverview(
                      context,
                      data,
                      complete,
                      state.canExecuteWrites,
                    ),
                    canExecuteWrites: state.canExecuteWrites,
                    writeBusy: widget.writeBusy,
                    submitProgress: widget.submitProgress,
                    onSubmit: widget.onSubmit,
                  ),
                );
              },
            ),
      ),
    );
  }
}
