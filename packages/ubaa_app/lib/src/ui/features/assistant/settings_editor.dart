import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_app/ai_endpoint.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/form_page.dart';
import 'consent.dart';
import 'settings_models.dart';

class AiSettingsEditor extends StatefulWidget {
  const AiSettingsEditor({
    required this.service,
    required this.generation,
    this.profile,
    this.firstQuestion = false,
    super.key,
  });
  final ValueListenable<int> generation;
  final AiService service;
  final AiModelProfile? profile;
  final bool firstQuestion;

  @override
  State<AiSettingsEditor> createState() => _AiSettingsEditorState();
}

class _AiSettingsEditorState extends State<AiSettingsEditor> {
  // 只有自定义名称才固定不变。默认名称随实际接收方更新。
  late final _name = TextEditingController(
    text: widget.profile?.name == _suggestedName ? null : widget.profile?.name,
  );
  late final _address = TextEditingController(text: widget.profile?.baseUrl);
  late final _model = TextEditingController(text: widget.profile?.model);
  final _secret = TextEditingController();
  final _modelFilter = TextEditingController();
  final _addressFocus = FocusNode();
  final _errors = <TextEditingController, String>{};
  final _details = GlobalKey();
  final _fields = GlobalKey();
  final _modelListKey = GlobalKey();
  late AiProtocol _protocol =
      widget.profile?.protocol ?? AiProtocol.openAiResponses;
  late bool _protocolLocked = widget.profile?.protocolLocked ?? false;
  AiDialect? _explicitDialect;
  late AiReasoningEffort _reasoningEffort =
      widget.profile?.reasoningEffort ?? AiReasoningEffort.auto;
  late AiProbeRecord? _savedProbe = widget.profile?.probe;
  late final int _generation;
  AiRequestCancellation? _request;
  AiCapabilities? _report;
  List<String>? _fetchedModels;
  String? _keyRecipient, _error;
  bool _showKey = false,
      _writing = false,
      _listing = false,
      _showModels = false;

  String get _url => _address.text.trim();
  AiProtocol get _effectiveProtocol => _protocolLocked
      ? _protocol
      : (_report?.protocol ?? inferAiProtocolHint(_url));
  AiDialect get _dialect => _effectiveProtocol != AiProtocol.openAiChat
      ? AiDialect.auto
      : _explicitDialect ??
            (widget.profile != null && !_moved
                ? widget.profile!.dialect
                : AiDialect.auto);
  String? get _key => _secret.text.trim().isEmpty ? null : _secret.text.trim();
  bool get _busy => _writing || _request != null;
  bool get _current =>
      _generation == widget.generation.value &&
      ModalRoute.isCurrentOf(context) == true;
  bool get _moved =>
      widget.profile != null &&
      !sameAiRecipient(
        widget.profile!.baseUrl,
        _url,
        previous: widget.profile!.protocol,
        protocol: _effectiveProtocol,
      );
  bool get _sameModel => !_moved && widget.profile?.model == _model.text.trim();
  bool get _sameConnection =>
      _sameModel &&
      _effectiveProtocol == widget.profile?.protocol &&
      _key == null &&
      _dialect == widget.profile?.dialect;
  AiProbeRecord? get _probe =>
      _report?.record ?? (_sameConnection ? _savedProbe : null);

  @override
  void initState() {
    super.initState();
    _generation = widget.generation.value;
    widget.generation.addListener(_cancel);
    _addressFocus.addListener(_addressSettled);
  }

  @override
  void dispose() {
    widget.generation.removeListener(_cancel);
    _cancel();
    _addressFocus.dispose();
    _name.dispose();
    _address.dispose();
    _model.dispose();
    _secret.dispose();
    _modelFilter.dispose();
    super.dispose();
  }

  void _cancel() {
    _request?.cancel();
    _request = null;
  }

  void _changed([TextEditingController? field]) {
    _cancel();
    _report = null;
    _error = null;
    if (field != _model && field != _name) {
      _fetchedModels = null;
      _showModels = false;
      _modelFilter.clear();
    }
    if (field == null) {
      _errors.clear();
    } else {
      _errors.remove(field);
      if (field == _address) _errors.remove(_secret);
    }
  }

  // 输入中的地址可能暂时不合法。离开地址栏或发起请求时才比较实际接收方。
  void _addressSettled() {
    if (!_addressFocus.hasFocus && mounted) setState(_bindKey);
  }

  void _bindKey() {
    if (_keyRecipient != null &&
        !sameAiRecipient(
          _keyRecipient!,
          _url,
          previous: _effectiveProtocol,
          protocol: _effectiveProtocol,
        )) {
      _secret.clear();
      _showKey = false;
    }
    _keyRecipient = _key != null && validAiEndpoint(_url) ? _url : null;
  }

  void _selectProtocol(AiProtocol? value) {
    final current = _protocolLocked ? _protocol : null;
    if (_writing || value == current) return;
    setState(() {
      _changed();
      if (value == null) {
        _protocolLocked = false;
        _protocol = inferAiProtocolHint(_url);
      } else {
        _protocolLocked = true;
        _protocol = value;
      }
      _explicitDialect = null;
    });
  }

  void _setModel(String id) => setState(() {
    _changed(_model);
    _model.text = id;
    _showModels = false;
  });

  Future<void> _pasteKey() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted || !_current || _writing) return;
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('剪贴板没有可粘贴的文本')));
      return;
    }
    setState(() {
      _changed(_secret);
      _secret.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      _keyRecipient = validAiEndpoint(_url) ? _url : null;
    });
  }

  String get _suggestedName {
    final model = _model.text.trim();
    if (!validAiEndpoint(_url)) return model;
    final host = Uri.parse(_url).host;
    return host.isNotEmpty ? host : model;
  }

  AiModelProfile _connection({bool listOnly = false}) => AiModelProfile(
    id: widget.profile?.id ?? '',
    name: _name.text.trim().isEmpty ? _suggestedName : _name.text.trim(),
    baseUrl: _url,
    model: listOnly ? '' : _model.text.trim(),
    protocol: _effectiveProtocol,
    protocolLocked: _protocolLocked,
    dialect: _dialect,
    reasoningEffort: _reasoningEffort,
    consentConfirmed: _moved || (widget.profile?.consentConfirmed ?? true),
    probe: _probe,
  );

  void _reveal(GlobalKey key) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_current) return;
      if (key.currentContext case final target?) {
        Scrollable.ensureVisible(target, alignment: .4);
      }
    });
  }

  bool _validate({bool listOnly = false}) {
    FocusScope.of(context).unfocus();
    _bindKey();
    final key = _key;
    _errors.clear();
    if (!validAiEndpoint(_url)) {
      _errors[_address] = '请输入 HTTP 或 HTTPS 服务地址，不要包含账号或查询参数。';
    }
    if (key == null &&
        aiEndpointRequiresKey(_url) &&
        (widget.profile == null || _moved)) {
      _errors[_secret] = _moved ? '地址已更改，请输入新服务的 API 密钥' : '请输入 API 密钥';
    }
    if (!listOnly && _model.text.trim().isEmpty) _errors[_model] = '请输入模型名称';
    for (final field in [_name, _address, if (!listOnly) _model]) {
      final text = field.text.trim();
      if (text.isNotEmpty && key != null && text.contains(key)) {
        _errors.putIfAbsent(field, () => '此处包含 API 密钥，请只在 API 密钥栏填写');
      }
    }
    setState(() => _error = null);
    if (_errors.isEmpty) return true;
    _reveal(_fields);
    return false;
  }

  Future<void> _inspectConnection({bool listOnly = false}) async {
    if (_busy || !_validate(listOnly: listOnly)) return;
    final draft = _connection(listOnly: listOnly);
    final token = AiRequestCancellation();
    setState(() {
      _request = token;
      _listing = listOnly;
    });
    List<String>? models;
    try {
      if (listOnly) {
        models = await widget.service.listModels(
          draft,
          _key,
          cancellation: token,
        );
      } else {
        final result = await widget.service.test(
          draft,
          _key,
          cancellation: token,
        );
        if (!token.isCancelled && mounted && _current) {
          if (!_protocolLocked) _protocol = result.protocol;
          if (_sameConnection) _savedProbe = result.record;
          _report = result;
          _reveal(_details);
        }
      }
    } on Object catch (error) {
      if (!token.isCancelled && mounted && _current) {
        final message = error is AiException ? error.message : null;
        _error = listOnly
            ? '${message ?? '获取模型列表失败。'}可手动填写模型名称。'
            : message ?? '测试连接失败，请检查地址、模型名称和网络后重试。';
      }
    } finally {
      if (mounted && identical(_request, token)) {
        setState(() => _request = null);
      }
    }
    if (models == null || token.isCancelled || !mounted || !_current) return;
    if (models.isEmpty) {
      setState(() {
        _fetchedModels = null;
        _showModels = false;
        _error = '服务没有返回模型，可手动填写模型名称。';
      });
      return;
    }
    setState(() {
      _fetchedModels = models;
      _showModels = true;
      _modelFilter.clear();
    });
    _reveal(_modelListKey);
  }

  Future<void> _write({bool delete = false}) async {
    if (_busy || (!delete && !_validate())) return;
    final profile = delete ? widget.profile! : _connection();
    setState(() {
      _writing = true;
      _error = null;
    });
    try {
      if (delete) {
        final agreed = await uiConfirmIrreversible(
          context,
          generation: widget.generation,
          title: '删除模型服务？',
          message: '将删除「${profile.name}」的配置和 API 密钥，保留本机历史对话。此操作无法撤销。',
          action: '确认删除',
          danger: true,
        );
        if (!agreed || !mounted || !_current) return;
        await widget.service.delete(profile.id);
      } else {
        if (profile.consentConfirmed &&
            profile.requiresConfirmation(widget.profile)) {
          final agreed = await confirmAiAccess(
            context,
            generation: widget.generation,
            draft: profile,
          );
          if (!agreed || !mounted || !_current) return;
        }
        await widget.service.save(profile, _key);
      }
      if (mounted && _current) Navigator.pop(context, true);
    } on Object catch (error) {
      _error = error is AiException
          ? error.message
          : delete
          ? '删除失败，请重试'
          : '保存失败，请重试';
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<bool>(
    canPop: !_writing,
    onPopInvokedWithResult: (popped, _) {
      if (popped) _cancel();
    },
    child: UiFormScaffold(
      title: widget.firstQuestion
          ? '连接第一个模型'
          : widget.profile == null
          ? '添加服务'
          : '编辑服务',
      canClose: !_writing,
      error: _error,
      primary: FilledButton(
        onPressed: _busy ? null : _write,
        child: const Text('保存'),
      ),
      secondary: _request != null
          ? OutlinedButton(
              onPressed: () => setState(_cancel),
              child: Text(_listing ? '取消获取' : '取消测试'),
            )
          : OutlinedButton(
              onPressed: _writing ? null : _inspectConnection,
              child: Text(_report == null ? '测试连接' : '重新测试'),
            ),
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _connectionFields(),
            if (_probe case final probe?)
              AiProbeDetails(
                key: _details,
                record: probe,
                report: _error == null && _request == null ? _report : null,
                saveBeforeTest: widget.profile != null && !_sameConnection,
              ),
            _advanced(),
            if (widget.profile != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Center(
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: Theme.of(context).colorScheme.error,
                    ),
                    onPressed: _busy ? null : () => _write(delete: true),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('删除服务'),
                  ),
                ),
              ),
          ],
        ),
      ],
    ),
  );

  Widget _section(String title, List<Widget> fields) => Card.outlined(
    margin: const EdgeInsets.only(bottom: 12),
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
    ),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 14),
          ...fields,
        ],
      ),
    ),
  );

  Widget _connectionFields() => Column(
    key: _fields,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (widget.firstQuestion)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
            '填写模型接口地址与密钥，本机模型可免密钥。',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      _section('连接配置', [
        TextField(
          controller: _address,
          focusNode: _addressFocus,
          enabled: !_writing,
          keyboardType: TextInputType.url,
          autocorrect: false,
          textInputAction: TextInputAction.next,
          onChanged: (_) => setState(() => _changed(_address)),
          decoration: InputDecoration(
            labelText: '服务地址',
            hintText: 'https://example.org/v1',
            errorText: _errors[_address],
            errorMaxLines: 3,
          ),
        ),
        const SizedBox(height: 16),
        _protocolSelector(),
        const SizedBox(height: 16),
        _keyField(),
      ]),
      _section('模型配置', [
        _modelField(),
        const SizedBox(height: 12),
        _models(),
        if (_showModels && _fetchedModels != null) ...[
          const SizedBox(height: 12),
          _inlineModelPicker(_fetchedModels!),
        ],
        const SizedBox(height: 16),
        _nameField(),
      ]),
    ],
  );

  Widget _protocolSelector() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final selectedValue = _protocolLocked ? _protocol : null;
    const options = <(AiProtocol?, String, String?)>[
      (null, '自动探测', '优先 OpenAI Responses，按需回退'),
      (AiProtocol.openAiChat, 'OpenAI Chat', null),
      (AiProtocol.openAiResponses, 'OpenAI Responses', null),
      (AiProtocol.anthropic, 'Anthropic Messages', null),
      (AiProtocol.gemini, 'Google Gemini', null),
    ];
    return Column(
      key: const ValueKey('ai-protocol-selector'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('接口协议', style: theme.textTheme.labelLarge),
        const SizedBox(height: 8),
        Material(
          color: colors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: colors.outlineVariant),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (index, (value, title, subtitle))
                  in options.indexed) ...[
                if (index > 0)
                  Divider(
                    height: 1,
                    color: colors.outlineVariant.withValues(alpha: .5),
                  ),
                Semantics(
                  inMutuallyExclusiveGroup: true,
                  checked: selectedValue == value,
                  button: true,
                  child: InkWell(
                    onTap: _writing ? null : () => _selectProtocol(value),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            selectedValue == value
                                ? Icons.radio_button_checked
                                : Icons.radio_button_off,
                            size: 20,
                            color: selectedValue == value
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: selectedValue == value
                                        ? FontWeight.w600
                                        : null,
                                  ),
                                ),
                                if (subtitle != null)
                                  Text(
                                    subtitle,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _nameField() => TextField(
    controller: _name,
    enabled: !_writing,
    textInputAction: TextInputAction.next,
    onChanged: (_) => setState(() {
      _errors.remove(_name);
      _error = null;
    }),
    decoration: InputDecoration(
      labelText: '服务名称',
      hintText: _suggestedName.isEmpty ? '留空自动使用主机名' : _suggestedName,
      errorText: _errors[_name],
      errorMaxLines: 2,
    ),
  );

  Widget _keyField() {
    final local = !aiEndpointRequiresKey(_url);
    return TextField(
      controller: _secret,
      enabled: !_writing,
      onChanged: (_) => setState(() {
        _changed(_secret);
        _keyRecipient = _key != null && validAiEndpoint(_url) ? _url : null;
      }),
      obscureText: !_showKey,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      autofillHints: null,
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(
        labelText: 'API 密钥',
        helperText: widget.profile != null && !_moved
            ? '留空则保留原密钥'
            : local
            ? '本机服务可以留空'
            : _moved
            ? '新地址需要新的密钥'
            : null,
        errorText: _errors[_secret],
        errorMaxLines: 2,
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: '粘贴密钥',
              onPressed: _writing ? null : _pasteKey,
              icon: const Icon(Icons.content_paste_outlined),
            ),
            IconButton(
              tooltip: _showKey ? '隐藏密钥' : '显示密钥',
              onPressed: _writing
                  ? null
                  : () => setState(() => _showKey = !_showKey),
              icon: Icon(
                _showKey
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _modelField() => TextField(
    controller: _model,
    enabled: !_writing,
    onChanged: (_) => setState(() => _changed(_model)),
    autocorrect: false,
    decoration: InputDecoration(
      labelText: '模型名称',
      hintText: '手动填写或从列表选择',
      errorText: _errors[_model],
      errorMaxLines: 2,
    ),
  );

  Widget _models() {
    final fetched = _fetchedModels;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 40),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            shape: const StadiumBorder(),
          ),
          onPressed: _busy ? null : () => _inspectConnection(listOnly: true),
          icon: const Icon(Icons.list_alt, size: 18),
          label: Text(
            _request != null && _listing
                ? '正在获取模型列表…'
                : fetched == null
                ? '获取模型列表'
                : '刷新模型列表',
          ),
        ),
        if (fetched != null)
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 40),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              shape: const StadiumBorder(),
            ),
            onPressed: _writing
                ? null
                : () => setState(() => _showModels = !_showModels),
            icon: Icon(
              _showModels ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
              size: 18,
            ),
            label: Text(_showModels ? '收起列表' : '选择模型（${fetched.length}）'),
          ),
      ],
    );
  }

  Widget _inlineModelPicker(List<String> models) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final query = _modelFilter.text.trim().toLowerCase();
    final visible = query.isEmpty
        ? models
        : models.where((id) => id.toLowerCase().contains(query)).toList();
    final current = _model.text.trim();
    return Material(
      key: _modelListKey,
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (models.length > 6)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
              child: TextField(
                controller: _modelFilter,
                enabled: !_writing,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search, size: 18),
                  hintText: '筛选模型名称',
                  suffixIcon: query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清除筛选',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () => setState(_modelFilter.clear),
                        ),
                ),
              ),
            ),
          if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                '没有匹配的模型，可直接在上方手动填写',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: visible.length,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  color: colors.outlineVariant.withValues(alpha: .5),
                ),
                itemBuilder: (context, index) {
                  final id = visible[index];
                  final selected = id == current;
                  return ListTile(
                    dense: true,
                    selected: selected,
                    title: Text(id),
                    trailing: selected
                        ? Icon(Icons.check, size: 18, color: colors.primary)
                        : null,
                    onTap: _writing ? null : () => _setModel(id),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _reasoningEffortField() {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('思考强度', style: theme.textTheme.labelLarge),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<AiReasoningEffort>(
            key: const ValueKey('ai-reasoning-effort'),
            showSelectedIcon: false,
            segments: [
              for (final effort in AiReasoningEffort.values)
                ButtonSegment(value: effort, label: Text(effort.label)),
            ],
            selected: {_reasoningEffort},
            onSelectionChanged: _writing
                ? null
                : (values) {
                    final next = values.first;
                    if (next == _reasoningEffort) return;
                    setState(() {
                      _reasoningEffort = next;
                      _error = null;
                    });
                  },
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '仅对支持思考强度的模型生效；不支持的档位将自动沿用模型默认。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _advanced() {
    final colors = Theme.of(context).colorScheme;
    final fields = <Widget>[
      if (_effectiveProtocol == AiProtocol.openAiChat || !_protocolLocked)
        DropdownButtonFormField<AiDialect>(
          isExpanded: true,
          initialValue: _dialect,
          decoration: const InputDecoration(labelText: '接口方言'),
          items: [
            for (final value in AiDialect.values)
              DropdownMenuItem(value: value, child: Text(value.label)),
          ],
          onChanged: _writing
              ? null
              : (value) {
                  if (value != null && value != _dialect) {
                    setState(() {
                      _changed();
                      _explicitDialect = value;
                    });
                  }
                },
        ),
      _reasoningEffortField(),
    ];
    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 12),
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        maintainState: true,
        title: const Text('高级选项'),
        childrenPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        children: [
          for (final (index, field) in fields.indexed) ...[
            if (index > 0) const SizedBox(height: 16),
            field,
          ],
        ],
      ),
    );
  }
}
