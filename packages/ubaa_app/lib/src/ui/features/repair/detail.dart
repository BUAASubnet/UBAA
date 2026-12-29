part of 'view.dart';

UiTagTone _repairStatusTone(String status) {
  final value = status.trim();
  if (value.isEmpty) return UiTagTone.neutral;
  if (value.contains('驳回') ||
      value.contains('拒绝') ||
      value.contains('取消') ||
      value.contains('退回') ||
      value.contains('失败')) {
    return UiTagTone.error;
  }
  if (value.contains('待') || value.contains('受理') || value.contains('派工')) {
    return UiTagTone.warning;
  }
  if (value.contains('完成') ||
      value.contains('办结') ||
      value.contains('已回复') ||
      value.contains('已评价') ||
      value.contains('已解决')) {
    return UiTagTone.primary;
  }
  return UiTagTone.neutral;
}

extension _RepairDetailCards on _RepairViewState {
  Widget _recordCard(BuildContext context, RepairRecord record) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final key = _recordKey(record);
    final expanded = _expanded.contains(key);
    final detail = _details[key];
    final loading = _detailLoading.contains(key);
    final error = _detailErrors[key];
    final photos = <String, RepairPhoto>{
      for (final photo in record.photos) photo.fileId: photo,
      if (expanded && detail != null)
        for (final photo in detail.photos) photo.fileId: photo,
    };
    final hasStatus = record.status.trim().isNotEmpty;
    final hasActions =
        record.kind != RepairKind.request || record.reviewTarget != null;
    return Card(
      key: ValueKey(key),
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (hasStatus) ...[
                      UiTag(
                        record.status,
                        tone: _repairStatusTone(record.status),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: SelectableText(
                        record.billNo,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
                if (record.fields.isNotEmpty || photos.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Divider(
                    height: 1,
                    color: colors.outlineVariant.withValues(alpha: 0.5),
                  ),
                  const SizedBox(height: 10),
                ],
                for (final field in record.fields)
                  DetailField(label: field.label, value: field.value),
                if (photos.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  UiChipStrip(
                    spacing: 8,
                    children: [
                      for (final (index, photo) in photos.values.indexed)
                        ActionChip(
                          avatar: const Icon(Icons.photo_outlined, size: 18),
                          label: Text(
                            photos.length == 1 ? '查看照片' : '照片 ${index + 1}',
                          ),
                          onPressed: widget.connecting
                              ? null
                              : () => _openPhoto(record, photo),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (hasActions)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Wrap(
                spacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (record.kind != RepairKind.request)
                    TextButton.icon(
                      onPressed: loading ? null : () => _toggleDetail(record),
                      icon: Icon(
                        expanded ? Icons.expand_less : Icons.expand_more,
                        size: 18,
                      ),
                      label: Text(expanded ? '收起详情' : '查看详情'),
                    ),
                  if (record.reviewTarget != null)
                    TextButton.icon(
                      onPressed: widget.connecting
                          ? null
                          : () => _openReview(record),
                      icon: const Icon(Icons.rate_review_outlined, size: 18),
                      label: Text(
                        record.reviewLabel?.isNotEmpty == true
                            ? record.reviewLabel!
                            : '评价',
                      ),
                    ),
                ],
              ),
            ),
          if (loading) const LoadingPlaceholder(compact: true),
          if (error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: UiInlineRetry(
                message: error.message,
                error: error,
                onRetry: () => _readDetail(record),
              ),
            ),
          if (expanded && detail != null) _detailBody(context, record, detail),
        ],
      ),
    );
  }

  Widget _detailBody(
    BuildContext context,
    RepairRecord record,
    RepairDetail detail,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final extraFields = detail.fields
        .where((field) => !record.fields.contains(field))
        .toList(growable: false);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Divider(
            height: 1,
            color: colors.outlineVariant.withValues(alpha: 0.65),
          ),
          const SizedBox(height: 12),
          for (final field in extraFields)
            DetailField(label: field.label, value: field.value),
          if (detail.progress.isNotEmpty) ...[
            if (extraFields.isNotEmpty) const SizedBox(height: 12),
            Text(
              '处理进度',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            for (final (index, step) in detail.progress.indexed)
              _progressStep(
                context,
                step,
                first: index == 0,
                last: index == detail.progress.length - 1,
              ),
          ],
          if (detail.progress.isEmpty)
            Text(
              '暂无服务处理进度',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }

  Widget _progressStep(
    BuildContext context,
    RepairProgress step, {
    required bool first,
    required bool last,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final meta = [
      step.time,
      step.handler,
    ].where((value) => value.trim().isNotEmpty).join(' · ');
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 18,
            child: Column(
              children: [
                const SizedBox(height: 3),
                Container(
                  width: first ? 14 : 10,
                  height: first ? 14 : 10,
                  decoration: BoxDecoration(
                    color: first
                        ? colors.primary.withValues(alpha: 0.16)
                        : null,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Container(
                    width: first ? 8 : 6,
                    height: first ? 8 : 6,
                    decoration: BoxDecoration(
                      color: first ? colors.primary : colors.outline,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                if (!last)
                  Expanded(
                    child: Container(
                      width: 1.5,
                      color: colors.outlineVariant.withValues(alpha: 0.8),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 0 : 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    step.stage,
                    scrollPhysics: const NeverScrollableScrollPhysics(),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: first ? FontWeight.w600 : FontWeight.w400,
                      color: first ? colors.onSurface : colors.onSurfaceVariant,
                    ),
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      meta,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openPhoto(RepairRecord record, RepairPhoto photo) async {
    final access = widget.access;
    final query = _query;
    if (access == null || query == null || widget.connecting || _openingModal) {
      return;
    }
    _openingModal = true;
    try {
      await showUiSheet<void>(
        context,
        enableDrag: false,
        builder: (_) => UiScopeBoundary(
          generation: _scope,
          child: _RepairPhotoView(
            service: access.service,
            query: query,
            billId: record.billId,
            billNo: record.billNo,
            photo: photo,
          ),
        ),
      );
    } finally {
      _openingModal = false;
    }
  }
}

class _RepairPhotoView extends StatefulWidget {
  const _RepairPhotoView({
    required this.service,
    required this.query,
    required this.billId,
    required this.billNo,
    required this.photo,
  });

  final RepairService service;
  final RepairListQuery query;
  final String billId;
  final String billNo;
  final RepairPhoto photo;

  @override
  State<_RepairPhotoView> createState() => _RepairPhotoViewState();
}

class _RepairPhotoViewState extends State<_RepairPhotoView> {
  bool _loading = true;
  UiError? _error;
  RepairImage? _image;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.service.photo(
        widget.query,
        billId: widget.billId,
        billNo: widget.billNo,
        fileId: widget.photo.fileId,
      );
      if (!mounted) return;
      setState(() {
        _image = result.data;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _repairError(error, '照片读取失败，请重试');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.photo.fileName.trim().isEmpty
        ? '照片'
        : widget.photo.fileName;
    return UiSheetBody(
      title: title,
      subtitle: '随手拍照片',
      onClose: () => Navigator.pop(context),
      children: [
        if (_loading)
          const LoadingPlaceholder(compact: true)
        else if (_error case final error?)
          UiInlineRetry(message: error.message, error: error, onRetry: _load)
        else if (_image case final image?)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 520),
            child: UiZoomableImage.memory(
              bytes: image.bytes,
              maxScale: 4,
              borderRadius: BorderRadius.circular(12),
              errorText: '照片无法显示',
            ),
          ),
      ],
    );
  }
}
