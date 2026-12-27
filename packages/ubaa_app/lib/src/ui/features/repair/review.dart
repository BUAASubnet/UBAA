part of 'view.dart';

enum RepairReviewOutcome { submitted, needsRefresh }

class RepairReviewPage extends StatefulWidget {
  const RepairReviewPage({
    required this.access,
    required this.query,
    required this.target,
    this.writesEnabled = true,
    this.generation,
    super.key,
  });

  final RepairAccess access;
  final RepairListQuery query;
  final RepairReviewTarget target;
  final bool writesEnabled;
  final ValueListenable<int>? generation;

  @override
  State<RepairReviewPage> createState() => _RepairReviewPageState();
}

class _RepairReviewPageState extends State<RepairReviewPage> {
  final _content = TextEditingController();
  RepairReviewView? _view;
  ConnectionMode? _route;
  int? _attitude;
  int? _efficiency;
  int? _quality;
  UiError? _error;
  bool _loading = true;
  bool _submitting = false;
  bool _unknown = false;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _revision++;
    _content.dispose();
    super.dispose();
  }

  int? _validScore(int? value) =>
      value != null && value >= 1 && value <= 5 ? value : null;

  Future<void> _load() async {
    final revision = ++_revision;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.access.service.review(
        widget.query,
        widget.target,
      );
      if (!mounted || revision != _revision) return;
      final view = result.data;
      setState(() {
        _view = view;
        _route = result.resolvedRoute;
        _attitude = _validScore(view.scores?.attitude);
        _efficiency = _validScore(view.scores?.efficiency);
        _quality = _validScore(view.scores?.quality);
        _content.text = view.content;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _loading = false;
        _error = _repairError(error, '评价读取失败，请重试');
      });
    }
  }

  bool get _canSubmit =>
      widget.writesEnabled &&
      !_submitting &&
      !_unknown &&
      !_loading &&
      _view?.state == RepairReviewState.editable &&
      _route != null &&
      _attitude != null &&
      _efficiency != null &&
      _quality != null;

  Future<void> _submit() async {
    if (!_canSubmit) return;
    final attitude = _attitude!;
    final efficiency = _efficiency!;
    final quality = _quality!;
    final route = _route!;
    final confirmed = await uiConfirmIrreversible(
      context,
      title: '提交评价',
      message: '确认提交本次评价？提交后请以学校页面显示为准。',
      action: '提交',
      dismiss: '取消',
      generation: widget.generation,
    );
    if (!confirmed || !mounted || _submitting || _unknown) return;
    final input = RepairReviewInput(
      target: _view?.target ?? widget.target,
      scores: RepairScores(
        attitude: attitude,
        efficiency: efficiency,
        quality: quality,
      ),
      content: _content.text.trim(),
    );
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final runWrite = widget.access.runWrite;
      if (runWrite != null) {
        await runWrite(
          () => widget.access.service.reviewSubmit(widget.query, input, route),
        );
      } else {
        await widget.access.service.reviewSubmit(widget.query, input, route);
      }
      if (!mounted) return;
      setState(() => _submitting = false);
      Navigator.pop(context, RepairReviewOutcome.submitted);
    } on Object catch (error) {
      if (!mounted) return;
      final issue = _repairError(error, '评价提交失败，请稍后重试');
      final unknown = _repairUnknown(error, issue);
      setState(() {
        _submitting = false;
        _error = issue;
        if (unknown) _unknown = true;
      });
    }
  }

  void _close() {
    if (_submitting) return;
    Navigator.pop(context, _unknown ? RepairReviewOutcome.needsRefresh : null);
  }

  Widget _scoreRow({
    required String label,
    required int? value,
    required ValueChanged<int>? onChanged,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
          if (onChanged == null)
            Semantics(
              label: value == null ? '未评分' : '$value 星',
              child: Row(
                children: [
                  for (var score = 1; score <= 5; score++)
                    Icon(
                      (value ?? 0) >= score ? Icons.star : Icons.star_border,
                      color: colors.primary,
                    ),
                ],
              ),
            )
          else
            Expanded(
              child: Wrap(
                children: [
                  for (var score = 1; score <= 5; score++)
                    IconButton(
                      tooltip: '$label $score 星',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => onChanged(score),
                      icon: Icon(
                        (value ?? 0) >= score ? Icons.star : Icons.star_border,
                        color: (value ?? 0) >= score ? colors.primary : null,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _readOnlyBody(BuildContext context, RepairReviewView view) {
    final content = view.content.trim();
    return UiFormSection(
      title: '评价详情',
      description: view.state == RepairReviewState.readOnly
          ? '学校仅提供查看，不能修改评分或再次评价。'
          : '当前仅可查看，暂不能提交评价。',
      children: [
        if (view.target.billNo.trim().isNotEmpty)
          DetailField(label: '单号', value: view.target.billNo),
        _scoreRow(label: '服务态度', value: view.scores?.attitude, onChanged: null),
        _scoreRow(
          label: '处理效率',
          value: view.scores?.efficiency,
          onChanged: null,
        ),
        _scoreRow(label: '服务质量', value: view.scores?.quality, onChanged: null),
        DetailField(label: '评价内容', value: content.isEmpty ? '未填写' : content),
      ],
    );
  }

  Widget _editableBody(BuildContext context, RepairReviewView view) {
    final editable = !_submitting && !_unknown;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UiFormSection(
          title: '服务评价',
          description: '三项评分均为 1 至 5 星',
          children: [
            _scoreRow(
              label: '服务态度',
              value: _attitude,
              onChanged: editable
                  ? (score) => setState(() {
                      _attitude = score;
                      _error = null;
                    })
                  : null,
            ),
            _scoreRow(
              label: '处理效率',
              value: _efficiency,
              onChanged: editable
                  ? (score) => setState(() {
                      _efficiency = score;
                      _error = null;
                    })
                  : null,
            ),
            _scoreRow(
              label: '服务质量',
              value: _quality,
              onChanged: editable
                  ? (score) => setState(() {
                      _quality = score;
                      _error = null;
                    })
                  : null,
            ),
          ],
        ),
        UiFormSection(
          title: '评价内容',
          children: [
            TextFormField(
              controller: _content,
              enabled: editable,
              maxLines: 5,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: const InputDecoration(
                labelText: '评价内容（选填）',
                alignLabelWithHint: true,
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final view = _view;
    final editable =
        widget.writesEnabled && view?.state == RepairReviewState.editable;
    final missingScores =
        _attitude == null || _efficiency == null || _quality == null;
    final warning = UbaaTheme.warning(Theme.of(context).colorScheme);
    final hint =
        !_unknown && editable && !_loading && !_submitting && view != null
        ? missingScores
              ? '请选择三项评分后提交'
              : _route == null
              ? '尚未确定连接路线，请重新打开评价后再试'
              : null
        : null;
    final secondary = !_unknown && editable && view != null
        ? TextButton(
            onPressed: _submitting ? null : _close,
            child: const Text('取消'),
          )
        : null;
    final primary = _unknown
        ? FilledButton(onPressed: _close, child: const Text('返回并刷新'))
        : editable && view != null
        ? FilledButton(
            onPressed: _canSubmit ? _submit : null,
            child: _submitting
                ? const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LoadingGlyph(),
                      SizedBox(width: 8),
                      Text('提交中…'),
                    ],
                  )
                : const Text('提交评价'),
          )
        : FilledButton(
            onPressed: _submitting ? null : _close,
            child: const Text('关闭'),
          );
    return PopScope(
      canPop: !_submitting && !_unknown,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _unknown) _close();
      },
      child: UiFormScaffold(
        title: view?.state == RepairReviewState.readOnly ? '查看评价' : '评价',
        onClose: _submitting ? null : _close,
        canClose: !_submitting,
        error: _unknown || view == null ? null : _error?.message,
        hint: hint,
        secondary: secondary,
        primary: primary,
        children: [
          if (_unknown)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: warning.withValues(alpha: .08),
                borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.warning_amber_rounded, color: warning),
                  const SizedBox(width: 8),
                  const Expanded(child: Text('评价提交结果未确认，请返回列表刷新核对，勿重复提交。')),
                ],
              ),
            ),
          if (_loading)
            const LoadingPlaceholder(compact: true)
          else if (view == null && _error != null)
            UiInlineRetry(
              message: _error!.message,
              error: _error,
              onRetry: _load,
            )
          else if (view != null)
            if (editable)
              _editableBody(context, view)
            else
              _readOnlyBody(context, view),
        ],
      ),
    );
  }
}
