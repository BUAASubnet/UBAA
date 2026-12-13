import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../common/detail_fields.dart' show DetailField, FeatureDetailCard;
import '../../common/detail_paging.dart';
import '../../shared/infinite_scroll.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../shared/when.dart' show uiShortDateTime;
import '../../theme.dart';
import '../assistant/suggestions.dart';
import '../../write/cgyy/draft.dart' show CgyyFormContext;
import '../../write/cgyy/form.dart'
    show uiCollectCgyyReservation, uiCgyyActionKey;
import '../../write_callbacks.dart';
import '../../write/cgyy/hangzhou_form.dart' show uiAskHangzhouCgyyCancelReason;

part 'order_row.dart';

/// 研讨室订单列表的展示、取消和预约表单。
class CgyyDetailList extends StatefulWidget {
  const CgyyDetailList({
    required this.details,
    required this.paging,
    required this.filter,
    required this.formContext,
    required this.writesEnabled,
    required this.query,
    this.hangzhou,
    this.onNavigate,
    this.onCancel,
    this.onSubmit,
  });

  final List<FeatureDetail> details;
  final FeatureDetailPaging paging;
  final String filter;
  final CgyyFormContext formContext;
  final bool writesEnabled;
  final FeatureQuery query;
  final Future<void> Function(FeatureReadNavigation)? onNavigate;
  final HangzhouCgyyWriteCallbacks? hangzhou;
  final CgyyCancelStarter? onCancel;
  final CgyyReservationStarter? onSubmit;

  @override
  State<CgyyDetailList> createState() => _CgyyDetailListState();
}

class _CgyyDetailListState extends State<CgyyDetailList> {
  int _filterGeneration = 0;

  @override
  void didUpdateWidget(covariant CgyyDetailList oldWidget) {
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
    final paging = widget.paging;
    return InfiniteScroll(
      onLoadMore: paging.onLoadMore,
      loading: paging.loading,
      error: paging.error,
      hasMore: paging.hasMore,
      child: KeyedSubtree(
        key: ValueKey((paging.generation, _filterGeneration)),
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
    final cancel = _cgyyCancelAction(detail);
    if (detail.presentation case CgyyOrderPresentation order) {
      return _cgyyOrderRow(context, detail, order, cancel);
    }
    if (detail.presentation case CgyyLockPresentation lock) {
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
    final reservation = _cgyyReserveAction(detail);
    return FeatureDetailCard(
      detail: detail,
      actions: [
        ..._cancelFields(cancel),
        if (_hangzhouCancelButton(detail) case final button?) button,
        ..._reserveFields(context, reservation),
      ],
    );
  }

  Widget? _hangzhouCancelButton(FeatureDetail detail) {
    final callbacks = widget.hangzhou;
    final action = detail.action<HangzhouCgyyCancelAction>();
    if (callbacks == null || action == null || !action.isUsable) return null;
    final original = widget.details;
    return TextButton(
      onPressed: !widget.writesEnabled
          ? null
          : () async {
              final reason = await uiAskHangzhouCgyyCancelReason(context);
              if (mounted &&
                  reason != null &&
                  widget.writesEnabled &&
                  identical(original, widget.details) &&
                  identical(callbacks, widget.hangzhou)) {
                await callbacks.cancel(action, reason);
              }
            },
      style: TextButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.error,
      ),
      child: const Text('取消预约'),
    );
  }

  CgyyCancelAction? _cgyyCancelAction(FeatureDetail detail) {
    final action = detail.action<CgyyCancelAction>();
    return action?.hasCanonicalTarget == true ? action : null;
  }

  CgyyReserveAction? _cgyyReserveAction(FeatureDetail detail) {
    final action = detail.action<CgyyReserveAction>();
    return action != null && _isUsableCgyyReserveAction(action) ? action : null;
  }

  bool _isUsableCgyyReserveAction(CgyyReserveAction action) =>
      action.eligibility == ActionEligibility.allowed &&
      action.venueSiteId > 0 &&
      action.reservationDate.trim().isNotEmpty &&
      action.spaceId > 0 &&
      action.timeId > 0 &&
      action.timeOrdinal >= 0 &&
      (action.venueSpaceGroupId == null || action.venueSpaceGroupId! > 0);

  List<CgyyReserveAction> _cgyyReserveCandidates(CgyyReserveAction target) {
    final seen = <String>{};
    final candidates = <CgyyReserveAction>[];
    for (final detail in widget.details) {
      final candidate = _cgyyReserveAction(detail);
      if (candidate == null ||
          candidate.venueSiteId != target.venueSiteId ||
          candidate.reservationDate.trim() != target.reservationDate.trim() ||
          candidate.spaceId != target.spaceId ||
          candidate.venueSpaceGroupId != target.venueSpaceGroupId) {
        continue;
      }
      if (seen.add(uiCgyyActionKey(candidate))) candidates.add(candidate);
    }
    candidates.sort(
      (left, right) => left.timeOrdinal.compareTo(right.timeOrdinal),
    );
    return List<CgyyReserveAction>.unmodifiable(candidates);
  }

  List<Widget> _cancelFields(CgyyCancelAction? action) => [
    if (action != null && widget.onCancel != null) ...[
      const SizedBox(height: 12),
      _cgyyCancelButton(action),
    ],
  ];

  Widget _cgyyCancelButton(CgyyCancelAction action) => TextButton(
    onPressed: widget.writesEnabled ? () => widget.onCancel!(action) : null,
    style: TextButton.styleFrom(
      foregroundColor: Theme.of(context).colorScheme.error,
    ),
    child: const Text('取消预约'),
  );

  List<Widget> _reserveFields(
    BuildContext context,
    CgyyReserveAction? action,
  ) => [
    if (action != null && widget.onSubmit != null) ...[
      const SizedBox(height: 12),
      OutlinedButton.icon(
        onPressed: widget.writesEnabled
            ? () => _showReservationForm(context, action)
            : null,
        icon: const Icon(Icons.event_available),
        label: const Text('预约研讨室'),
      ),
    ],
  ];

  Future<void> _showReservationForm(
    BuildContext context,
    CgyyReserveAction target,
  ) async {
    final original = widget.details;
    final submit = widget.onSubmit;
    await uiCollectCgyyReservation(
      context,
      target,
      _cgyyReserveCandidates(target),
      formContext: widget.formContext.withSubmit(
        submit == null
            ? null
            : (input) async {
                if (mounted &&
                    widget.writesEnabled &&
                    identical(original, widget.details)) {
                  await submit(input);
                }
              },
      ),
      actionLabels: {
        for (final detail in widget.details)
          if (detail.action<CgyyReserveAction>() case final action?)
            uiCgyyActionKey(action): detail.title,
      },
    );
  }
}
