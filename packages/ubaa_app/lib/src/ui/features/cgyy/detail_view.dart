import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/detail_paging.dart';
import '../../common/feature_detail.dart';
import '../../common/feature_feed_controller.dart' show FeatureReadPage;
import '../../write/cgyy/draft.dart';
import '../../write_callbacks.dart';
import 'detail_list.dart';
import 'lock_display.dart' show UbaaCgyyLockDisplayView;
import 'reservation_flow.dart' show CgyyReservationFlow;

typedef CgyyDetailPresentation = ({
  int lockRefreshRevision,
  bool onlyAvailable,
  VoidCallback onShowAll,
});

class CgyyDetailView extends FeatureDetailView {
  CgyyDetailView.forPage(
    FeatureReadPage page, {
    this.openLockDisplay,
    this.readLockDisplay,
    this.loadPurposes,
    this.loadDefaults,
    this.saveDefaults,
    this.hangzhou,
    required this.presentation,
    required bool visible,
    required bool writeBusy,
    required int readCacheEpoch,
    this.onCancel,
    this.onSubmit,
  }) : paging = page.paging,
       super(
         key: page.pageKey,
         feature: page.snapshot.feature,
         snapshot: page.snapshot,
         query: page.query,
         visible: visible,
         readCacheEpoch: readCacheEpoch,
         writeBusy: writeBusy,
         onBack: page.onBack,
         onRetry: page.onRetry,
         onQuery: page.onQuery,
         onNavigate: page.onNavigate,
         onSwitchView: page.onSwitchView,
         backLabel: page.backLabel,
       );

  final CgyyLockDisplayOpen? openLockDisplay;
  final CgyyLockDisplayRead? readLockDisplay;
  final Future<FeatureResult> Function(bool forceRefresh)? loadPurposes;
  final Future<CgyyReservationDefaults?> Function()? loadDefaults;
  final Future<void> Function(CgyyReservationDefaults)? saveDefaults;
  final HangzhouCgyyWriteCallbacks? hangzhou;
  final FeatureDetailPaging paging;
  final CgyyDetailPresentation presentation;
  final CgyyCancelStarter? onCancel;
  final CgyyReservationStarter? onSubmit;

  @override
  State<FeatureDetailView> createState() => _CgyyDetailViewState();
}

class _CgyyDetailViewState extends FeatureDetailViewState {
  CgyyDetailView get _page => widget as CgyyDetailView;
  final _draft = CgyyFormDraft();

  CgyyFormContext get _formContext => CgyyFormContext(
    draft: _draft,
    loadPurposes: _page.loadPurposes,
    loadDefaults: _page.loadDefaults,
    saveDefaults: _page.saveDefaults,
    route: widget.snapshot.resolvedRoute,
  );

  bool get _isReservation => {
    FeatureQueryView.summary,
    FeatureQueryView.cgyyDayInfo,
  }.contains(widget.query?.view ?? FeatureQueryView.summary);

  @override
  void selectView(FeatureQueryView view) {
    final navigate = widget.onNavigate;
    if (view == FeatureQueryView.cgyyLockCode && navigate != null) {
      // 门锁密码叠在当前页之上打开，返回时回到原分段。
      unawaited(
        navigate(
          const FeatureReadNavigation(
            feature: FeatureId.cgyy,
            query: FeatureQuery(view: FeatureQueryView.cgyyLockCode),
          ),
        ),
      );
    } else {
      super.selectView(view);
    }
  }

  @override
  void didUpdateWidget(covariant FeatureDetailView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.readCacheEpoch != widget.readCacheEpoch) _draft.clear();
  }

  @override
  void dispose() {
    _draft.clear();
    _draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.query?.view == FeatureQueryView.cgyyLockCode) {
      return UbaaCgyyLockDisplayView(
        open: _page.openLockDisplay,
        read: _page.readLockDisplay,
        visible: widget.visible,
        refreshRevision: _page.presentation.lockRefreshRevision,
      );
    }
    return super.build(context);
  }

  @override
  Widget wrapDetails(Widget child) => _isReservation
      ? CgyyReservationFlow(
          snapshot: widget.snapshot,
          query: widget.query ?? const FeatureQuery(),
          cacheEpoch: widget.readCacheEpoch,
          fallback: child,
          onRetry: widget.onRetry,
          writeBusy: widget.writeBusy,
          onSubmit: widget.feature == FeatureId.cgyy ? _page.onSubmit : null,
          hangzhou: _page.hangzhou,
          hangzhouVenue: widget.feature == FeatureId.hangzhouCgyy,
          formContext: _formContext,
          onQuery: widget.onQuery,
          onlyAvailable: _page.presentation.onlyAvailable,
          onShowAll: _page.presentation.onShowAll,
        )
      : child;

  @override
  Widget buildDetails(BuildContext context) => CgyyDetailList(
    details: widget.snapshot.details,
    paging: _page.paging,
    filter: _isReservation ? '' : searchText,
    formContext: _formContext,
    writesEnabled:
        (widget.snapshot.status != FeatureLoadStatus.loading ||
            _page.paging.loading) &&
        !widget.writeBusy,
    query: widget.query ?? const FeatureQuery(),
    onNavigate: widget.onNavigate,
    hangzhou: _page.hangzhou,
    onCancel: widget.feature == FeatureId.cgyy ? _page.onCancel : null,
    onSubmit: widget.feature == FeatureId.cgyy ? _page.onSubmit : null,
  );
}
