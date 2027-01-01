part of 'view.dart';

enum IhomeEvaluateOutcome { submitted, needsRefresh }

class IhomeEvaluateAppealPage extends StatefulWidget {
  const IhomeEvaluateAppealPage({
    required this.service,
    required this.appeal,
    this.generation,
    super.key,
  });

  final IhomeService service;
  final IhomeAppeal appeal;
  final ValueListenable<int>? generation;

  @override
  State<IhomeEvaluateAppealPage> createState() =>
      _IhomeEvaluateAppealPageState();
}

class _IhomeEvaluateAppealPageState extends State<IhomeEvaluateAppealPage> {
  final _content = TextEditingController();
  IhomePendingEvaluationDepartment? _department;
  ConnectionMode? _route;
  int? _speed;
  int? _satisfaction;
  int? _degree;
  UiError? _error;
  bool _loading = true;
  bool _submitting = false;
  bool _unknown = false;
  bool _submittedAny = false;
  String? _lastEvaluatedDepartment;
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

  Future<void> _load() async {
    final revision = ++_revision;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.service.waitEvaluationDepartment(
        widget.appeal.id,
      );
      if (!mounted || revision != _revision) return;
      setState(() {
        _department = result.data;
        _route = result.resolvedRoute;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _loading = false;
        _error = _ihomeError(error, '待评价部门读取失败，请重试');
      });
    }
  }

  bool get _canSubmit =>
      !_loading &&
      !_submitting &&
      !_unknown &&
      _department != null &&
      _route != null &&
      _speed != null &&
      _satisfaction != null &&
      _degree != null;

  Future<void> _submit() async {
    if (!_canSubmit) return;
    final content = _content.text.trim();
    if (content.runes.length > 500) {
      setState(
        () => _error = const UiError(
          code: UbaaErrorCode.invalidInput,
          title: '请检查表单',
          message: '评价内容不能超过 500 字',
        ),
      );
      return;
    }
    final department = _department!;
    final route = _route!;
    final speed = _speed!;
    final satisfaction = _satisfaction!;
    final degree = _degree!;
    final confirmed = await uiConfirmIrreversible(
      context,
      title: '提交评价',
      message: '确认提交对「${department.name}」的评价？提交后不可修改。',
      action: '提交',
      dismiss: '取消',
      generation: widget.generation,
    );
    if (!confirmed || !mounted || _submitting || _unknown) return;
    final request = IhomeSubmitEvaluationRequest(
      appealId: widget.appeal.id,
      departmentCode: department.code,
      speed: speed,
      satisfaction: satisfaction,
      degree: degree,
      content: content,
    );
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final result = await widget.service.submitEvaluation(request, route);
      if (!mounted) return;
      if (result.data case final nextDepartment?) {
        setState(() {
          _submittedAny = true;
          _lastEvaluatedDepartment = department.name;
          _department = nextDepartment;
          _route = result.resolvedRoute;
          _speed = null;
          _satisfaction = null;
          _degree = null;
          _content.clear();
          _submitting = false;
          _error = null;
        });
        return;
      }
      setState(() => _submitting = false);
      Navigator.pop(context, IhomeEvaluateOutcome.submitted);
    } on Object catch (error) {
      if (!mounted) return;
      final issue = _ihomeError(error, '评价提交失败，请稍后重试');
      final unknown = _ihomeUnknown(error, issue);
      setState(() {
        _submitting = false;
        _error = issue;
        if (unknown) _unknown = true;
      });
    }
  }

  void _close() {
    if (_submitting) return;
    Navigator.pop(
      context,
      _unknown
          ? IhomeEvaluateOutcome.needsRefresh
          : _submittedAny
          ? IhomeEvaluateOutcome.submitted
          : null,
    );
  }

  void _closeRefresh() {
    if (_submitting) return;
    Navigator.pop(
      context,
      _submittedAny
          ? IhomeEvaluateOutcome.submitted
          : IhomeEvaluateOutcome.needsRefresh,
    );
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
            width: 96,
            child: Text(
              label,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Wrap(
              children: [
                for (var score = 1; score <= 5; score++)
                  IconButton(
                    tooltip: '$label $score 星',
                    visualDensity: VisualDensity.compact,
                    onPressed: onChanged == null
                        ? null
                        : () => onChanged(score),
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final warning = UbaaTheme.warning(colors);
    final department = _department;
    final editable = !_submitting && !_unknown;
    final missingScores =
        _speed == null || _satisfaction == null || _degree == null;
    final hint = !_unknown && !_loading && !_submitting && department != null
        ? missingScores
              ? '请选择三项评分后提交'
              : _route == null
              ? '尚未确定连接路线，请重新打开评价后再试'
              : null
        : null;
    final secondary = !_unknown && !_loading && department != null
        ? TextButton(
            onPressed: _submitting ? null : _close,
            child: const Text('取消'),
          )
        : null;
    final primary = _unknown
        ? FilledButton(onPressed: _close, child: const Text('返回并刷新'))
        : !_loading && _error == null && department == null
        ? FilledButton(onPressed: _closeRefresh, child: const Text('返回并刷新'))
        : department != null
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
      canPop: !_submitting && !_unknown && !_submittedAny,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && (_unknown || _submittedAny)) _close();
      },
      child: UiFormScaffold(
        title: '评价诉求',
        onClose: _submitting ? null : _close,
        canClose: !_submitting,
        error: _unknown || (_loading == false && department == null)
            ? null
            : _error?.message,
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
          if (_submittedAny && department != null)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.primaryContainer.withValues(alpha: .5),
                borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.check_circle_outline, color: colors.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '已完成对「${_lastEvaluatedDepartment ?? '上一部门'}」的评价，请继续评价下一部门「${department.name}」。',
                    ),
                  ),
                ],
              ),
            ),
          if (_loading)
            const LoadingPlaceholder(compact: true)
          else if (department == null && _error != null)
            UiInlineRetry(
              message: _error!.message,
              error: _error,
              onRetry: _load,
            )
          else if (department == null)
            const UiStatePanel(
              compact: true,
              icon: Icons.check_circle_outline,
              title: '该诉求已完成评价',
            )
          else ...[
            UiFormSection(
              title: '待评价部门',
              children: [
                Text(
                  department.name,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (widget.appeal.content.trim().isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    widget.appeal.content,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
            UiFormSection(
              title: '服务评价',
              description: '三项评分均为 1 至 5 星',
              children: [
                _scoreRow(
                  label: '响应时间',
                  value: _speed,
                  onChanged: editable
                      ? (score) => setState(() {
                          _speed = score;
                          _error = null;
                        })
                      : null,
                ),
                _scoreRow(
                  label: '回复满意度',
                  value: _satisfaction,
                  onChanged: editable
                      ? (score) => setState(() {
                          _satisfaction = score;
                          _error = null;
                        })
                      : null,
                ),
                _scoreRow(
                  label: '问题解决程度',
                  value: _degree,
                  onChanged: editable
                      ? (score) => setState(() {
                          _degree = score;
                          _error = null;
                        })
                      : null,
                ),
              ],
            ),
            UiFormSection(
              title: '评价内容',
              children: [
                TextField(
                  controller: _content,
                  enabled: editable,
                  maxLength: 500,
                  minLines: 3,
                  maxLines: 6,
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                  decoration: const InputDecoration(
                    hintText: '请输入评价内容（选填）',
                    alignLabelWithHint: true,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
