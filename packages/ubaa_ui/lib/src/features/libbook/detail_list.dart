import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../common/detail_fields.dart' show FeatureDetailCard;
import '../../common/detail_paging.dart';
import '../../shared/dialogs/sheet.dart'
    show showUiSheet, UiInfoRow, UiSheetBody;
import '../../shared/infinite_scroll.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../shared/when.dart' show uiShortRange;
import '../../theme.dart';
import '../../common/tag.dart';
import '../../write_callbacks.dart';

/// 图书馆预约列表的展示和写入按钮。
class LibbookDetailList extends StatefulWidget {
  const LibbookDetailList({
    required this.details,
    this.onReserve,
    this.onCancel,
    this.writesEnabled = true,
    this.filter = '',
    this.paging = const FeatureDetailPaging(),
  });

  final List<FeatureDetail> details;
  final LibbookReserveStarter? onReserve;
  final LibbookCancelStarter? onCancel;
  final bool writesEnabled;
  final String filter;
  final FeatureDetailPaging paging;

  @override
  State<LibbookDetailList> createState() => _LibbookDetailListState();
}

class _LibbookDetailListState extends State<LibbookDetailList> {
  int _filterGeneration = 0;

  @override
  void didUpdateWidget(covariant LibbookDetailList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filter != widget.filter) _filterGeneration++;
  }

  List<FeatureDetail> _filteredDetails() {
    final filter = widget.filter.trim().toLowerCase();
    if (filter.isEmpty) return widget.details;
    return widget.details
        .where(
          (detail) => <String>[
            detail.title,
            if (detail.subtitle case final subtitle?) subtitle,
            for (final field in detail.fields) ...[field.label, field.value],
          ].any((value) => value.toLowerCase().contains(filter)),
        )
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final details = _filteredDetails();
    return InfiniteScroll(
      onLoadMore: widget.paging.onLoadMore,
      loading: widget.paging.loading,
      error: widget.paging.error,
      hasMore: widget.paging.hasMore,
      child: KeyedSubtree(
        key: ValueKey((widget.paging.generation, _filterGeneration)),
        child: details.isEmpty
            ? const RefreshViewport(child: Center(child: Text('没有匹配的详情')))
            : ListView.separated(
                padding: UbaaTheme.pageInsets(context, top: 8),
                itemCount: details.length,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (context, index) =>
                    _buildRow(context, details[index]),
              ),
      ),
    );
  }

  Widget _buildRow(BuildContext context, FeatureDetail detail) {
    final cancel = detail.action<LibbookCancelAction>();
    final canCancel =
        cancel?.eligibility == ActionEligibility.allowed &&
        cancel!.bookingId.trim().isNotEmpty &&
        cancel.page > 0 &&
        cancel.limit > 0;
    if (detail.presentation case LibbookBookingPresentation booking) {
      return _bookingRow(context, detail, booking, cancel, canCancel);
    }
    final reserve = detail.action<LibbookReserveAction>();
    final canReserve =
        reserve?.eligibility == ActionEligibility.allowed &&
        <String>[
          reserve!.areaId,
          reserve.seatId,
          reserve.day,
          reserve.segment,
          reserve.startTime,
          reserve.endTime,
        ].every((value) => value.trim().isNotEmpty);
    return FeatureDetailCard(
      detail: detail,
      actions: [
        ..._cancelFields(cancel, canCancel),
        ..._reserveFields(context, reserve, canReserve),
      ],
    );
  }

  Widget _bookingRow(
    BuildContext context,
    FeatureDetail detail,
    LibbookBookingPresentation booking,
    LibbookCancelAction? action,
    bool canCancel,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    // 上游开始和结束可能带完整日期，只有时刻时补上日期。
    final range =
        uiShortRange(
          booking.beginTime.contains('-') || booking.day.trim().isEmpty
              ? booking.beginTime
              : '${booking.day} ${booking.beginTime}',
          booking.endTime.contains('-') || booking.day.trim().isEmpty
              ? booking.endTime
              : '${booking.day} ${booking.endTime}',
        ) ??
        '${booking.beginTime}–${booking.endTime}';
    final seat = '座位 ${booking.seatNumber}';
    final place =
        booking.areaName.trim().isEmpty ||
            booking.areaName.trim() == booking.seatNumber.trim()
        ? seat
        : '${booking.areaName} · $seat';
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    booking.name,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                UiTag(
                  booking.statusName.isEmpty ? '状态未说明' : booking.statusName,
                ),
                IconButton(
                  tooltip: '预约详情',
                  icon: const Icon(Icons.info_outline, size: 20),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => showUiSheet<void>(
                    context,
                    builder: (context) => UiSheetBody(
                      title: booking.name,
                      subtitle: booking.statusName.isEmpty
                          ? null
                          : booking.statusName,
                      children: [
                        UiInfoRow(
                          icon: Icons.confirmation_number_outlined,
                          text: booking.id,
                          label: '预约编号',
                        ),
                        for (final field in detail.fields)
                          if (field.value.trim().isNotEmpty)
                            UiInfoRow(
                              icon: Icons.info_outline,
                              text: field.value,
                              label: field.label,
                            ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(range, style: theme.textTheme.bodyMedium),
                  const SizedBox(height: 2),
                  Text(
                    place,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            ..._cancelFields(action, canCancel),
          ],
        ),
      ),
    );
  }

  List<Widget> _cancelFields(LibbookCancelAction? action, bool canCancel) =>
      <Widget>[
        if (action != null &&
            widget.onCancel != null &&
            action.eligibility != ActionEligibility.denied) ...<Widget>[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: !widget.writesEnabled
                ? null
                : canCancel
                ? () => widget.onCancel!(action)
                : null,
            icon: const Icon(Icons.event_busy),
            label: const Text('取消预约'),
          ),
        ],
      ];

  List<Widget> _reserveFields(
    BuildContext context,
    LibbookReserveAction? action,
    bool canReserve,
  ) => <Widget>[
    if (action != null && widget.onReserve != null) ...<Widget>[
      const SizedBox(height: 12),
      OutlinedButton.icon(
        onPressed: !widget.writesEnabled
            ? null
            : canReserve
            ? () => widget.onReserve!(action)
            : null,
        icon: const Icon(Icons.event_available),
        label: const Text('预约此座位'),
      ),
      if (!canReserve && action.eligibility == ActionEligibility.denied)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            '该座位当前不可预约。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
    ],
  ];
}
