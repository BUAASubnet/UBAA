part of 'view.dart';

enum IhomeCreateOutcome { created, needsRefresh }

class IhomeCreateAppealPage extends StatefulWidget {
  const IhomeCreateAppealPage({
    required this.service,
    required this.config,
    required this.expectedRoute,
    this.generation,
    super.key,
  });

  final IhomeService service;
  final IhomeConfig config;
  final ConnectionMode expectedRoute;
  final ValueListenable<int>? generation;

  @override
  State<IhomeCreateAppealPage> createState() => _IhomeCreateAppealPageState();
}

class _IhomeCreateAppealPageState extends State<IhomeCreateAppealPage> {
  final _content = TextEditingController();
  late int _categoryId;
  bool _publicVisible = true;
  bool _anonymous = false;
  bool _submitting = false;
  bool _unknown = false;
  UiError? _error;

  @override
  void initState() {
    super.initState();
    _categoryId = widget.config.categories.first.id;
  }

  @override
  void dispose() {
    _content.dispose();
    super.dispose();
  }

  IhomeCategory? get _selectedCategory => widget.config.categories
      .where((item) => item.id == _categoryId)
      .firstOrNull;

  Future<void> _submit() async {
    if (_submitting || _unknown) return;
    final content = _content.text.trim();
    if (content.isEmpty) {
      setState(
        () => _error = const UiError(
          code: UbaaErrorCode.invalidInput,
          title: '请检查表单',
          message: '请输入诉求内容',
        ),
      );
      return;
    }
    if (content.runes.length > 300) {
      setState(
        () => _error = const UiError(
          code: UbaaErrorCode.invalidInput,
          title: '请检查表单',
          message: '诉求内容不能超过 300 字',
        ),
      );
      return;
    }
    final category = _selectedCategory;
    if (category == null) {
      setState(
        () => _error = const UiError(
          code: UbaaErrorCode.invalidInput,
          title: '请检查表单',
          message: '请选择诉求分类',
        ),
      );
      return;
    }
    final publicVisible = widget.config.openToUsersEnabled
        ? _publicVisible
        : true;
    final anonymous = widget.config.anonymousEnabled ? _anonymous : false;
    final visibilityLabel = widget.config.openToUsersEnabled
        ? (publicVisible ? '公开，其他同学可见' : '仅自己可见')
        : '公开';
    final summary = <String>[
      '分类：${category.name}',
      '可见性：$visibilityLabel',
      if (widget.config.anonymousEnabled) '匿名：${anonymous ? '是' : '否'}',
      '提交后不可撤回或直接修改，结果未核对前请勿重复提交。',
    ].join('\n');
    final confirmed = await uiConfirmIrreversible(
      context,
      title: '确认提交诉求',
      message: summary,
      action: '提交',
      dismiss: '取消',
      generation: widget.generation,
    );
    if (!confirmed || !mounted || _submitting || _unknown) return;
    final request = IhomeCreateAppealRequest(
      categoryId: category.id,
      content: content,
      publicVisible: publicVisible,
      anonymous: anonymous,
    );
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.service.createAppeal(request, widget.expectedRoute);
      if (!mounted) return;
      setState(() => _submitting = false);
      Navigator.pop(context, IhomeCreateOutcome.created);
    } on Object catch (error) {
      if (!mounted) return;
      final issue = _ihomeError(error, '提交失败，请稍后重试');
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
    Navigator.pop(context, _unknown ? IhomeCreateOutcome.needsRefresh : null);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final warning = UbaaTheme.warning(colors);
    final editable = !_submitting && !_unknown;
    final selectedDesc = _selectedCategory?.desc.trim() ?? '';
    return PopScope(
      canPop: !_submitting && !_unknown,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _unknown) _close();
      },
      child: UiFormScaffold(
        title: widget.config.appealTitle,
        onClose: _submitting ? null : _close,
        canClose: !_submitting,
        error: _unknown ? null : _error?.message,
        secondary: _unknown
            ? null
            : TextButton(
                onPressed: _submitting ? null : _close,
                child: const Text('取消'),
              ),
        primary: _unknown
            ? FilledButton(onPressed: _close, child: const Text('返回列表核对'))
            : FilledButton(
                onPressed: _submitting ? null : _submit,
                child: _submitting
                    ? const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          LoadingGlyph(),
                          SizedBox(width: 8),
                          Text('提交中…'),
                        ],
                      )
                    : const Text('提交诉求'),
              ),
        children: [
          if (_unknown)
            Container(
              margin: const EdgeInsets.only(bottom: 16),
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
                  const Expanded(child: Text('诉求提交结果未确认，请勿重复提交，返回「我的诉求」核对。')),
                ],
              ),
            ),
          UiFormSection(
            title: '诉求分类',
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final category in widget.config.categories)
                    ChoiceChip(
                      label: Text(category.name),
                      selected: _categoryId == category.id,
                      onSelected: editable
                          ? (_) => setState(() {
                              _categoryId = category.id;
                              _error = null;
                            })
                          : null,
                    ),
                ],
              ),
              if (selectedDesc.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  selectedDesc,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
          UiFormSection(
            title: '诉求内容',
            children: [
              TextField(
                controller: _content,
                enabled: editable,
                maxLength: 300,
                minLines: 4,
                maxLines: 8,
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                decoration: InputDecoration(
                  hintText: widget.config.appealPrompt,
                  alignLabelWithHint: true,
                ),
              ),
            ],
          ),
          if (widget.config.openToUsersEnabled ||
              widget.config.anonymousEnabled)
            UiFormSection(
              title: '发布设置',
              children: [
                if (widget.config.openToUsersEnabled)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('公开可见'),
                    subtitle: Text(_publicVisible ? '公开，其他同学可见' : '仅自己可见'),
                    value: _publicVisible,
                    onChanged: editable
                        ? (value) => setState(() => _publicVisible = value)
                        : null,
                  ),
                if (widget.config.anonymousEnabled)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('匿名发布'),
                    subtitle: const Text('诉求将会被审核，审核通过后显示该诉求（一天限用一次）'),
                    value: _anonymous,
                    onChanged: editable
                        ? (value) => setState(() => _anonymous = value)
                        : null,
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
