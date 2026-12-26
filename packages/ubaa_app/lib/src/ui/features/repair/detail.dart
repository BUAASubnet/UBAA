part of 'view.dart';

extension _RepairDetailCards on _RepairViewState {
  Widget _recordCard(BuildContext context, RepairRecord record) {
    final key = _recordKey(record);
    final expanded = _expanded.contains(key);
    final detail = _details[key];
    final loading = _detailLoading.contains(key);
    final error = _detailErrors[key];
    return Card(
      key: ValueKey(key),
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (record.status.trim().isNotEmpty) UiTag(record.status),
                    if (record.status.trim().isNotEmpty)
                      const SizedBox(width: 8),
                    Expanded(
                      child: SelectableText(
                        record.billNo,
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurfaceVariant,
                            ),
                      ),
                    ),
                  ],
                ),
                if (record.fields.isNotEmpty) const SizedBox(height: 8),
                for (final field in record.fields)
                  DetailField(label: field.label, value: field.value),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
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
                    label: const Text('评价'),
                  ),
              ],
            ),
          ),
          if (loading) const LinearProgressIndicator(),
          if (error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: UiInlineRetry(
                message: error.message,
                error: error,
                onRetry: () => _readDetail(record),
              ),
            ),
          if (expanded && detail != null) _detailBody(context, detail),
        ],
      ),
    );
  }

  bool _sameFields(List<RepairField> a, List<RepairField> b) {
    if (a.length != b.length) return false;
    for (var index = 0; index < a.length; index++) {
      if (a[index].label != b[index].label ||
          a[index].value != b[index].value) {
        return false;
      }
    }
    return true;
  }

  Widget _detailBody(BuildContext context, RepairDetail detail) {
    final showFields = !_sameFields(
      _records
              .where(
                (record) =>
                    record.kind == detail.kind &&
                    record.billId == detail.billId &&
                    record.billNo == detail.billNo,
              )
              .firstOrNull
              ?.fields ??
          const [],
      detail.fields,
    );
    final empty =
        !showFields && detail.photos.isEmpty && detail.progress.isEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(height: 1),
          const SizedBox(height: 12),
          if (showFields)
            for (final field in detail.fields)
              DetailField(label: field.label, value: field.value),
          if (detail.photos.isNotEmpty) ...[
            if (showFields) const SizedBox(height: 10),
            Text(
              '照片',
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final photo in detail.photos)
                  ActionChip(
                    avatar: const Icon(Icons.photo_outlined, size: 18),
                    label: Text(
                      photo.fileName.trim().isEmpty ? '查看照片' : photo.fileName,
                    ),
                    onPressed: () => _openPhoto(detail, photo),
                  ),
              ],
            ),
          ],
          if (detail.progress.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              '处理进度',
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 8),
            for (final (index, step) in detail.progress.indexed)
              _progressStep(
                context,
                step,
                last: index == detail.progress.length - 1,
              ),
          ],
          if (empty)
            Text(
              '暂无更多详情',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }

  Widget _progressStep(
    BuildContext context,
    RepairProgress step, {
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
            width: 16,
            child: Column(
              children: [
                const SizedBox(height: 6),
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: colors.primary,
                    shape: BoxShape.circle,
                  ),
                ),
                if (!last)
                  Expanded(
                    child: Container(width: 1.5, color: colors.outlineVariant),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 0 : 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    step.stage,
                    scrollPhysics: const NeverScrollableScrollPhysics(),
                  ),
                  if (meta.isNotEmpty)
                    Text(
                      meta,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openPhoto(RepairDetail detail, RepairPhoto photo) async {
    final access = widget.access;
    final query = _query;
    if (access == null || query == null) return;
    await showUiSheet<void>(
      context,
      builder: (_) => UiScopeBoundary(
        generation: _scope,
        child: _RepairPhotoView(
          service: access.service,
          query: query,
          billId: detail.billId,
          billNo: detail.billNo,
          photo: photo,
        ),
      ),
    );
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

  @override
  void dispose() {
    final image = _image;
    _image = null;
    if (image != null) _evictImage(image);
    super.dispose();
  }

  void _evictImage(RepairImage image) {
    unawaited(
      MemoryImage(
        image.bytes,
      ).evict(cache: PaintingBinding.instance.imageCache),
    );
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
      final previous = _image;
      setState(() {
        _image = result.data;
        _loading = false;
      });
      if (previous != null && !identical(previous.bytes, result.data.bytes)) {
        _evictImage(previous);
      }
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
            child: InteractiveViewer(
              minScale: 1,
              maxScale: 4,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.memory(
                  image.bytes,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: Text('照片无法显示')),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
