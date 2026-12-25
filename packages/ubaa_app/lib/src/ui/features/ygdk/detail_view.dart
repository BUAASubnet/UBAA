import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/detail_paging.dart';
import '../../common/feature_detail.dart';
import '../../common/feature_feed_controller.dart' show FeatureReadPage;
import '../../write/ygdk/draft.dart';
import '../../write_callbacks.dart';
import 'detail_list.dart';
import 'home_flow.dart';

typedef YgdkReminderView = ({
  YgdkReminderSettings? settings,
  String? error,
  ValueChanged<bool>? onChanged,
});

class YgdkDetailView extends FeatureDetailView {
  const YgdkDetailView({
    required super.snapshot,
    required super.onBack,
    required super.onRetry,
    super.query,
    super.onQuery,
    super.onSwitchView,
    super.backLabel,
    super.readCacheEpoch,
    super.writeBusy,
    super.key,
    required this.paging,
    required this.reminder,
    this.recordsReadback,
    this.onSubmit,
    this.onPickPhoto,
    this.onCapturePhoto,
  }) : super(feature: FeatureId.ygdk);

  factory YgdkDetailView.forPage(
    FeatureReadPage page, {
    required YgdkReminderView reminder,
    required bool writeBusy,
    required int readCacheEpoch,
    FeatureSnapshot? recordsReadback,
    YgdkSubmitStarter? onSubmit,
    YgdkPhotoPicker? onPickPhoto,
    YgdkPhotoPicker? onCapturePhoto,
  }) => YgdkDetailView(
    key: page.pageKey,
    snapshot: page.snapshot,
    query: page.query,
    readCacheEpoch: readCacheEpoch,
    writeBusy: writeBusy,
    paging: page.paging,
    onBack: page.onBack,
    onRetry: page.onRetry,
    onQuery: page.onQuery,
    onSwitchView: page.onSwitchView,
    backLabel: page.backLabel,
    recordsReadback: recordsReadback,
    reminder: reminder,
    onSubmit: onSubmit,
    onPickPhoto: onPickPhoto,
    onCapturePhoto: onCapturePhoto,
  );

  final FeatureSnapshot? recordsReadback;
  final FeatureDetailPaging paging;
  final YgdkReminderView reminder;
  final YgdkSubmitStarter? onSubmit;
  final YgdkPhotoPicker? onPickPhoto;
  final YgdkPhotoPicker? onCapturePhoto;

  @override
  State<FeatureDetailView> createState() => _YgdkDetailViewState();
}

class _YgdkDetailViewState extends FeatureDetailViewState {
  YgdkDetailView get _page => widget as YgdkDetailView;
  final _draft = YgdkFormDraft();

  YgdkFormContext get _formContext =>
      YgdkFormContext(draft: _draft, route: widget.snapshot.resolvedRoute);

  YgdkPhotoPicker? get _pickPhoto =>
      _page.onSubmit == null ? null : _page.onPickPhoto;
  YgdkPhotoPicker? get _capturePhoto =>
      _page.onSubmit == null ? null : _page.onCapturePhoto;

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
  Widget wrapDetails(Widget child) =>
      (widget.query?.view ?? FeatureQueryView.summary) ==
          FeatureQueryView.summary
      ? YgdkHomeFlow(
          formContext: _formContext,
          snapshot: widget.snapshot,
          recordsReadback: _page.recordsReadback,
          reminderSettings: _page.reminder.settings,
          reminderError: _page.reminder.error,
          onReminderChanged: _page.reminder.onChanged,
          query: widget.query ?? const FeatureQuery(),
          cacheEpoch: widget.readCacheEpoch,
          filter: searchText,
          searchField: buildSearchField(context),
          fallback: child,
          onQuery: widget.onQuery,
          onSubmit: _page.onSubmit,
          onPickPhoto: _pickPhoto,
          onCapturePhoto: _capturePhoto,
        )
      : child;

  @override
  Widget buildDetails(BuildContext context) => YgdkDetailList(
    details: widget.snapshot.details,
    formContext: _formContext,
    onSubmit: _page.onSubmit,
    onPickPhoto: _pickPhoto,
    onCapturePhoto: _capturePhoto,
    writesEnabled:
        (widget.snapshot.status != FeatureLoadStatus.loading ||
            _page.paging.loading) &&
        !widget.writeBusy,
    filter: searchText,
    paging: _page.paging,
  );
}
