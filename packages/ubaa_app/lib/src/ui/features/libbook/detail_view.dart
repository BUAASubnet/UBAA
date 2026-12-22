import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/detail_paging.dart';
import '../../common/feature_detail.dart';
import '../../write_callbacks.dart';
import '../../common/feature_feed_controller.dart' show FeatureReadPage;
import '../../shared/app_bar_slot.dart' show UiAppBarSlot;
import 'detail_list.dart';
import 'reservation_flow.dart'
    show LibbookReservationFlow, LibbookReservationFlowState;

/// 图书馆详情页承接预约流程和预约写入能力。
class LibbookDetailView extends FeatureDetailView {
  const LibbookDetailView({
    required super.snapshot,
    required super.onBack,
    required super.onRetry,
    super.query,
    super.onQuery,
    super.backLabel,
    super.onSwitchView,
    super.readCacheEpoch,
    super.writeBusy,
    super.key,
    this.paging = const FeatureDetailPaging(),
    this.onReserve,
    this.onCancel,
  }) : super(feature: FeatureId.libbook);

  factory LibbookDetailView.forPage(
    FeatureReadPage page, {
    required bool writeBusy,
    required int readCacheEpoch,
    LibbookReserveStarter? onReserve,
    LibbookCancelStarter? onCancel,
  }) => LibbookDetailView(
    key: page.pageKey,
    snapshot: page.snapshot,
    query: page.query,
    readCacheEpoch: readCacheEpoch,
    paging: page.paging,
    writeBusy: writeBusy,
    onBack: page.onBack,
    onRetry: page.onRetry,
    onQuery: page.onQuery,
    backLabel: page.backLabel,
    onSwitchView: page.onSwitchView,
    onReserve: onReserve,
    onCancel: onCancel,
  );

  final FeatureDetailPaging paging;
  final LibbookReserveStarter? onReserve;
  final LibbookCancelStarter? onCancel;

  @override
  State<FeatureDetailView> createState() => _LibbookDetailViewState();
}

class _LibbookDetailViewState extends FeatureDetailViewState {
  LibbookDetailView get _page => widget as LibbookDetailView;
  final _flowKey = GlobalKey<LibbookReservationFlowState>();

  @override
  Future<void>? refreshDetails() =>
      widget.onQuery == null ? null : _flowKey.currentState?.refresh();

  bool get _isReservation =>
      (widget.query?.view ?? FeatureQueryView.summary) !=
      FeatureQueryView.libbookBookings;

  @override
  Widget wrapDetails(Widget child) {
    if (_isReservation) {
      return LibbookReservationFlow(
        key: _flowKey,
        snapshot: widget.snapshot,
        query: widget.query ?? const FeatureQuery(),
        cacheEpoch: widget.readCacheEpoch,
        fallback: child,
        onReserve: _page.onReserve,
        onQuery: widget.onQuery,
      );
    }
    UiAppBarSlot.publish(context, FeatureId.libbook, null);
    return child;
  }

  @override
  Widget buildDetails(BuildContext context) => LibbookDetailList(
    details: widget.snapshot.details,
    onReserve: _page.onReserve,
    onCancel: _page.onCancel,
    writesEnabled:
        (widget.snapshot.status != FeatureLoadStatus.loading ||
            _page.paging.loading) &&
        !widget.writeBusy,
    filter: searchText,
    paging: _page.paging,
  );
}
