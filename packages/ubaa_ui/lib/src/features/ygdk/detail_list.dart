import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../common/detail_fields.dart' show FeatureDetailCard;
import '../../common/detail_paging.dart';
import '../../shared/infinite_scroll.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../theme.dart';
import '../../write/ygdk/draft.dart';
import '../../write/ygdk/form.dart' show uiCollectYgdkForm;
import '../../write_callbacks.dart';
import 'record_card.dart' show YgdkRecordCard, uiYgdkRecordSearchValues;

class YgdkDetailList extends StatefulWidget {
  const YgdkDetailList({
    required this.details,
    required this.paging,
    required this.filter,
    required this.formContext,
    required this.writesEnabled,
    this.onSubmit,
    this.onPickPhoto,
    this.onCapturePhoto,
  });

  final List<FeatureDetail> details;
  final FeatureDetailPaging paging;
  final String filter;
  final YgdkFormContext formContext;
  final bool writesEnabled;
  final YgdkSubmitStarter? onSubmit;
  final YgdkPhotoPicker? onPickPhoto;
  final YgdkPhotoPicker? onCapturePhoto;

  @override
  State<YgdkDetailList> createState() => _YgdkDetailListState();
}

class _YgdkDetailListState extends State<YgdkDetailList> {
  int _filterGeneration = 0;

  @override
  void didUpdateWidget(covariant YgdkDetailList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filter != widget.filter) _filterGeneration++;
  }

  @override
  Widget build(BuildContext context) {
    final filter = widget.filter.trim().toLowerCase();
    final details = filter.isEmpty
        ? widget.details
        : widget.details
              .where(
                (detail) => [
                  detail.title,
                  if (detail.presentation case YgdkRecordPresentation record)
                    ...uiYgdkRecordSearchValues(record),
                  ?detail.subtitle,
                  for (final field in detail.fields) ...[
                    field.label,
                    field.value,
                  ],
                ].any((value) => value.toLowerCase().contains(filter)),
              )
              .toList();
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
    if (detail.presentation case YgdkRecordPresentation record) {
      return YgdkRecordCard(record);
    }
    final action = detail.action<YgdkSubmitAction>();
    return FeatureDetailCard(
      detail: detail,
      actions: [
        if (action != null &&
            action.hasCanonicalTarget &&
            widget.onSubmit != null) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: widget.writesEnabled
                ? () => _showForm(context, action, detail.title)
                : null,
            icon: const Icon(Icons.directions_run),
            label: const Text('阳光打卡'),
          ),
        ],
      ],
    );
  }

  Future<void> _showForm(
    BuildContext context,
    YgdkSubmitAction action,
    String title,
  ) async {
    final original = widget.details;
    final input = await uiCollectYgdkForm(
      context,
      items: [
        FeatureDetail(title: title, actions: [action]),
      ],
      initialAction: action,
      onPickPhoto: widget.onPickPhoto,
      onCapturePhoto: widget.onCapturePhoto,
      formContext: widget.formContext,
    );
    if (input != null &&
        mounted &&
        widget.writesEnabled &&
        identical(original, widget.details)) {
      await widget.onSubmit?.call(input);
    }
  }
}
