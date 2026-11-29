import '../../shared/refresh.dart' show RefreshViewport;
import 'package:ubaa_ui/src/theme.dart';
import '../../shared/infinite_scroll.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/write_callbacks.dart';
import '../detail_fields.dart' show DetailField, FeatureDetailCard;
import '../../shared/dialogs/sheet.dart'
    show showUiSheet, UiSheetBody, UiInfoRow;
import '../../features/academic/content.dart'
    show AcademicResultContent, uiSupportsAcademicContent;
import '../../features/coursework/assignment_content.dart'
    show
        AssignmentCard,
        AssignmentContent,
        uiAssignmentSearchValues,
        uiSupportsAssignmentContent;
import '../../features/coursework/spoc_files_access.dart' show SpocFilesAccess;
import '../../features/coursework/course_participation.dart'
    show CourseParticipationContent, uiSupportsParticipationContent;
import '../../features/exam/timeline.dart' show uiAcademicSearchValues;
import '../../features/schedule/content.dart' show ScheduleContent;
import '../../features/ygdk/record_card.dart'
    show YgdkRecordCard, uiYgdkRecordSearchValues;
import '../../shared/text.dart' show uiNonBlank, uiHiddenAcademicField;
import '../../write/cgyy/draft.dart' show CgyyFormContext;
import '../../write/cgyy/form.dart'
    show uiCgyyActionKey, uiCollectCgyyReservation;
import '../../write/ygdk/draft.dart' show YgdkFormContext;
import '../../write/ygdk/form.dart' show uiCollectYgdkForm;
import '../../shared/when.dart' show uiShortDateTime, uiShortRange;
import '../tag.dart';

part 'evaluation_row.dart';
part 'cgyy_actions.dart';
part 'order_row.dart';
part 'evaluation_actions.dart';
part 'libbook_actions.dart';
part 'booking_row.dart';
part 'ygdk_actions.dart';
part 'cgyy_form.dart';
part 'ygdk_form.dart';

/// 详情列表的本地筛选只作用于 bridge 白名单字段。
class FeatureDetailList extends StatefulWidget {
  const FeatureDetailList({
    required this.feature,
    required this.details,
    this.writesEnabled = true,
    this.timeline,
    this.filter = '',
    this.pagination,
    this.paginationGeneration = 0,
    this.loadingMore = false,
    this.moreError,
    this.hasMore = false,
    this.onLoadMore,
    this.query,
    this.onQuery,
    this.onNavigate,
    this.filesAccess,
    this.onFetchSigninQr,
    this.onSaveSigninQr,
    this.onCheckSigninStatus,
    this.onCgyyCancelWrite,
    this.onLibbookReserveWrite,
    this.onLibbookCancelWrite,
    this.onCgyySubmitWrite,
    this.cgyyFormContext,
    this.ygdkFormContext,
    this.onEvaluationWrite,
    this.onYgdkSubmitWrite,
    this.onSpocSubmitWrite,
    this.pickSpocSubmitFile,
    this.onPickYgdkPhoto,
    this.onCaptureYgdkPhoto,
  });

  final String filter;
  final FeatureId feature;
  // 刷新中保留按钮及列表布局，只暂停旧结果携带的写入动作。
  final bool writesEnabled;
  final List<FeatureDetail> details;
  final ScheduleWeekOverview? timeline;
  final FeaturePagination? pagination;
  final int paginationGeneration;
  final bool loadingMore, hasMore;
  final String? moreError;
  final Future<void> Function()? onLoadMore;
  final FeatureQuery? query;
  final Future<void> Function(FeatureQuery query)? onQuery;
  final Future<void> Function(FeatureReadNavigation)? onNavigate;
  final SpocFilesAccess? filesAccess;
  final SigninCourseQrFetcher? onFetchSigninQr;
  final SigninQrImageSaver? onSaveSigninQr;
  final SigninStatusChecker? onCheckSigninStatus;
  final CgyyCancelStarter? onCgyyCancelWrite;
  final LibbookReserveStarter? onLibbookReserveWrite;
  final LibbookCancelStarter? onLibbookCancelWrite;
  final CgyyReservationStarter? onCgyySubmitWrite;
  final CgyyFormContext? cgyyFormContext;
  final YgdkFormContext? ygdkFormContext;
  final EvaluationSubmitStarter? onEvaluationWrite;
  final YgdkSubmitStarter? onYgdkSubmitWrite;
  final SpocSubmitStarter? onSpocSubmitWrite;
  final SpocSubmitFilePicker? pickSpocSubmitFile;
  final YgdkPhotoPicker? onPickYgdkPhoto;
  final YgdkPhotoPicker? onCaptureYgdkPhoto;

  @override
  State<FeatureDetailList> createState() => _FeatureDetailListState();
}

class _FeatureDetailListState extends State<FeatureDetailList> {
  int _filterGeneration = 0;
  final Set<String> _selectedEvaluationKeys = <String>{};

  @override
  void didUpdateWidget(covariant FeatureDetailList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filter != widget.filter) {
      _filterGeneration++;
    }
    final validKeys = <String>{
      for (final detail in widget.details)
        if (_evaluationSubmitTarget(detail) case final target?)
          target.selectionKey,
    };
    _selectedEvaluationKeys.removeWhere((key) => !validKeys.contains(key));
  }

  @override
  Widget build(BuildContext context) {
    final query = widget.filter.trim().toLowerCase();
    final details = query.isEmpty
        ? widget.details
        : widget.details
              .where((detail) {
                final values = <String>[
                  detail.title,
                  ...uiAssignmentSearchValues(detail.presentation),
                  ...uiAcademicSearchValues(detail.presentation),
                  if (detail.presentation case YgdkRecordPresentation record)
                    ...uiYgdkRecordSearchValues(record),
                  if (detail.subtitle case final subtitle?) subtitle,
                  for (final field in detail.fields) ...<String>[
                    field.label,
                    field.value,
                  ],
                ];
                return values.any(
                  (value) => value.toLowerCase().contains(query),
                );
              })
              .toList(growable: false);
    final visible = details;
    final pendingEvaluationsByKey = <String, EvaluationSubmitTarget>{};
    for (final detail in widget.details) {
      if (_evaluationSubmitTarget(detail) case final target?) {
        pendingEvaluationsByKey.putIfAbsent(target.selectionKey, () => target);
      }
    }
    final pendingEvaluations = pendingEvaluationsByKey.values.toList(
      growable: false,
    );
    final selectedEvaluations = pendingEvaluations
        .where(
          (target) => _selectedEvaluationKeys.contains(target.selectionKey),
        )
        .toList(growable: false);
    return Column(
      children: <Widget>[
        Expanded(
          child: InfiniteScroll(
            onLoadMore: widget.onLoadMore,
            loading: widget.loadingMore,
            error: widget.moreError,
            hasMore: widget.hasMore,
            child: KeyedSubtree(
              key: ValueKey((widget.paginationGeneration, _filterGeneration)),
              child:
                  details.isEmpty &&
                      widget.feature == FeatureId.schedule &&
                      widget.details.isNotEmpty &&
                      widget.details.every(
                        (d) => d.presentation is ScheduleCoursePresentation,
                      )
                  ? ScheduleContent(
                      details: const [],
                      timeline: widget.timeline,
                      timeSource: widget.details,
                      emptyMessage: '没有匹配的课程',
                    )
                  : details.isEmpty
                  ? RefreshViewport(
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              widget.feature == FeatureId.judge
                                  ? '暂无符合条件的希冀作业'
                                  : widget.feature == FeatureId.spoc
                                  ? '暂无符合条件的 SPOC 作业'
                                  : '没有匹配的详情',
                            ),
                          ],
                        ),
                      ),
                    )
                  : uiSupportsParticipationContent(widget.feature, visible)
                  ? CourseParticipationContent(
                      feature: widget.feature,
                      details: visible,
                      onFetchSigninQr: widget.onFetchSigninQr,
                      onSaveSigninQr: widget.onSaveSigninQr,
                      onCheckSigninStatus: widget.onCheckSigninStatus,
                      evaluationRow: (detail) =>
                          _evaluationCourseRow(detail, setState),
                    )
                  : uiSupportsAssignmentContent(widget.feature, visible)
                  ? AssignmentContent(
                      details: visible,
                      onNavigate: widget.onNavigate,
                      filesAccess: widget.filesAccess,
                      onSpocSubmitWrite: widget.onSpocSubmitWrite,
                      pickSpocSubmitFile: widget.pickSpocSubmitFile,
                      writesEnabled: widget.writesEnabled,
                    )
                  : uiSupportsAcademicContent(widget.feature, visible)
                  ? AcademicResultContent(
                      feature: widget.feature,
                      details: visible,
                      timeline: widget.timeline,
                      query: widget.query,
                      onQuery: widget.onQuery,
                      onNavigate: widget.onNavigate,
                    )
                  : ListView.separated(
                      padding: UbaaTheme.pageInsets(context, top: 8),
                      itemCount: visible.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 12),
                      itemBuilder: (context, index) =>
                          _buildRow(context, visible[index]),
                    ),
            ),
          ),
        ),
        // 选择评教课程后在底部操作，避免批量栏插在列表中间跳动。
        ..._evaluationBatchFields(
          setState,
          pendingEvaluations,
          selectedEvaluations,
        ),
      ],
    );
  }

  Widget _buildRow(BuildContext context, FeatureDetail detail) {
    if (uiSupportsAssignmentContent(widget.feature, [detail])) {
      return LayoutBuilder(
        builder: (context, constraints) => AssignmentCard(
          detail: detail,
          wide: constraints.maxWidth >= 708,
          onNavigate: widget.onNavigate,
          filesAccess: widget.filesAccess,
          onSpocSubmitWrite: widget.onSpocSubmitWrite,
          pickSpocSubmitFile: widget.pickSpocSubmitFile,
          writesEnabled: widget.writesEnabled,
        ),
      );
    }
    if (widget.feature == FeatureId.ygdk) {
      if (detail.presentation case YgdkRecordPresentation record) {
        return YgdkRecordCard(record);
      }
    }
    final cgyyCancelAction = _cgyyCancelAction(detail);
    final libbookCancelAction = detail.action<LibbookCancelAction>();
    final canLibbookCancel =
        libbookCancelAction?.eligibility == ActionEligibility.allowed &&
        libbookCancelAction!.bookingId.trim().isNotEmpty &&
        libbookCancelAction.page > 0 &&
        libbookCancelAction.limit > 0;
    if (widget.feature == FeatureId.libbook &&
        detail.presentation is LibbookBookingPresentation) {
      return _libbookBookingRow(
        context,
        detail,
        detail.presentation! as LibbookBookingPresentation,
        libbookCancelAction,
        canLibbookCancel,
      );
    }
    if (widget.feature == FeatureId.cgyy &&
        detail.presentation is CgyyOrderPresentation) {
      return _cgyyOrderRow(
        context,
        detail,
        detail.presentation! as CgyyOrderPresentation,
        cgyyCancelAction,
      );
    }
    if (detail.presentation case CgyyLockPresentation lock
        when widget.feature == FeatureId.cgyy) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              const Icon(Icons.lock_outline),
              const SizedBox(width: 12),
              Expanded(child: Text(lock.available ? '当前有可用门锁信息' : '当前无可用门锁信息')),
            ],
          ),
        ),
      );
    }
    return _buildFallbackCard(
      context,
      detail,
      cgyyCancelAction,
      libbookCancelAction,
      canLibbookCancel,
    );
  }

  Widget _buildFallbackCard(
    BuildContext context,
    FeatureDetail detail,
    CgyyCancelAction? cgyyCancelAction,
    LibbookCancelAction? libbookCancelAction,
    bool canLibbookCancel,
  ) {
    final libbookReserveAction = detail.action<LibbookReserveAction>();
    final cgyyReservation = _cgyyReserveAction(detail);
    final evaluation = _evaluationSubmitTarget(detail);
    final ygdkAction = _ygdkAction(detail);
    final canLibbookReserve =
        libbookReserveAction?.eligibility == ActionEligibility.allowed &&
        <String>[
          libbookReserveAction!.areaId,
          libbookReserveAction.seatId,
          libbookReserveAction.day,
          libbookReserveAction.segment,
          libbookReserveAction.startTime,
          libbookReserveAction.endTime,
        ].every((value) => value.trim().isNotEmpty);
    return FeatureDetailCard(
      detail: detail,
      actions: [
        ..._evaluationSelectionFields(setState, evaluation),
        ..._libbookCancelWriteFields(
          context,
          libbookCancelAction,
          canLibbookCancel,
        ),
        ..._cgyyCancelWriteFields(cgyyCancelAction),
        ..._libbookReserveWriteFields(
          context,
          libbookReserveAction,
          canLibbookReserve,
        ),
        ..._evaluationSubmitFields(evaluation),
        ..._cgyyReserveWriteFields(context, cgyyReservation),
        ..._ygdkWriteFields(context, ygdkAction, detail),
      ],
    );
  }
}
