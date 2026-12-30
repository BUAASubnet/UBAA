import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_app/ai_endpoint.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart' show openExternalUrl;

import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/form_page.dart';
import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../../theme.dart';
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
      _savingNow = false,
      _listing = false,
      _saveAfterProbe = false,
      _probeFailed = false,
      _protocolEdited = false,
      _showModels = false,
      _autoFilledName = false,
      _dismissedRecommendation = false;

  static final _deepSeekPlatformUri = Uri.parse(
    'https://platform.deepseek.com',
  );

  String get _url => _address.text.trim();
  AiProtocol get _effectiveProtocol {
    if (_protocolLocked) return _protocol;
    if (_report case final report?) return report.protocol;
    if (widget.profile case final saved?
        when !_protocolEdited &&
            sameAiRecipient(
              saved.baseUrl,
              _url,
              previous: saved.protocol,
              protocol: saved.protocol,
            )) {
      return saved.protocol;
    }
    return inferAiProtocolHint(_url);
  }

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
      _protocolLocked == widget.profile?.protocolLocked &&
      _key == null &&
      _dialect == widget.profile?.dialect;
  bool get _needsProbe =>
      _report == null && (widget.profile == null || !_sameConnection);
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
    _saveAfterProbe = false;
  }

  void _changed([TextEditingController? field]) {
    _cancel();
    _report = null;
    _probeFailed = false;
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
      _protocolEdited = true;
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

  bool get _isDeepSeekPresetApplied =>
      sameAiEndpoint(
        _url,
        AiProviderPreset.deepSeek.baseUrl,
        protocol: AiProviderPreset.deepSeek.protocol,
        previous: _effectiveProtocol,
      ) &&
      _protocolLocked &&
      _protocol == AiProviderPreset.deepSeek.protocol;

  void _applyDeepSeekPreset() {
    if (_writing) return;
    const preset = AiProviderPreset.deepSeek;
    if (_isDeepSeekPresetApplied) return;
    setState(() {
      _changed();
      _bindKey();
      _address.text = preset.baseUrl;
      _protocolEdited = true;
      _protocolLocked = true;
      _protocol = preset.protocol;
      _explicitDialect = null;
      if (_name.text.trim().isEmpty) {
        _name.text = preset.label;
        _autoFilledName = true;
      }
      _bindKey();
    });
  }

  Future<void> _openDeepSeekPlatform() async {
    if (await openExternalUrl(_deepSeekPlatformUri)) return;
    try {
      await Clipboard.setData(
        ClipboardData(text: _deepSeekPlatformUri.toString()),
      );
      if (mounted && _current) {
        UbaaFeedback.show(context, '无法打开浏览器，已复制链接');
      }
    } on Object {
      if (mounted && _current) {
        UbaaFeedback.show(
          context,
          '打开链接失败，请手动访问 https://platform.deepseek.com',
          kind: UbaaFeedbackKind.error,
        );
      }
    }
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
      UbaaFeedback.show(context, '剪贴板没有可粘贴的文本');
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

  Future<void> _fetchModels() async {
    if (_busy || !_validate(listOnly: true)) return;
    final draft = _connection(listOnly: true);
    final token = AiRequestCancellation();
    setState(() {
      _request = token;
      _listing = true;
      _saveAfterProbe = false;
    });
    List<String>? models;
    try {
      models = await widget.service.listModels(
        draft,
        _key,
        cancellation: token,
      );
    } on Object catch (error) {
      if (!token.isCancelled && mounted && _current) {
        final message = error is AiException ? error.message : null;
        _error = '${message ?? '获取模型列表失败。'}可手动填写模型名称。';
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

  Future<bool> _probeConnection({bool saving = false}) async {
    if (_busy || !_validate()) return false;
    final draft = _connection();
    final token = AiRequestCancellation();
    setState(() {
      _request = token;
      _listing = false;
      _saveAfterProbe = saving;
      _probeFailed = false;
    });
    try {
      final result = await widget.service.test(
        draft,
        _key,
        cancellation: token,
      );
      if (!token.isCancelled && mounted && _current) {
        if (!_protocolLocked) _protocol = result.protocol;
        _report = result;
        if (_sameConnection) _savedProbe = result.record;
        _probeFailed = false;
        if (!saving) _reveal(_details);
        return true;
      }
      return false;
    } on Object catch (error) {
      if (!token.isCancelled && mounted && _current) {
        final message = error is AiException ? error.message : null;
        _error = message ?? '测试连接失败，请检查地址、模型名称和网络后重试。';
        if (_needsProbe) _probeFailed = true;
      }
      return false;
    } finally {
      if (mounted && identical(_request, token)) {
        setState(() {
          _request = null;
          _saveAfterProbe = false;
        });
      }
    }
  }

  Future<void> _testAndSave() async {
    final passed = await _probeConnection(saving: true);
    if (!passed || !mounted || !_current) return;
    await _write();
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
          if (!agreed || !mounted || !_current) {
            if (_report != null) _reveal(_details);
            return;
          }
        }
        if (mounted) setState(() => _savingNow = true);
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
      if (mounted) {
        setState(() {
          _writing = false;
          _savingNow = false;
        });
      }
    }
  }

  Widget _primaryAction() {
    if (_savingNow) {
      return const FilledButton(onPressed: null, child: Text('保存中…'));
    }
    if (_request != null && !_listing && _saveAfterProbe) {
      return const FilledButton(onPressed: null, child: Text('正在测试…'));
    }
    if (_needsProbe) {
      return FilledButton(
        onPressed: _busy ? null : _testAndSave,
        child: const Text('测试并保存'),
      );
    }
    return FilledButton(
      onPressed: _busy ? null : _write,
      child: const Text('保存'),
    );
  }

  Widget? _secondaryAction() {
    if (_request != null) {
      return OutlinedButton(
        onPressed: () => setState(_cancel),
        child: Text(_listing ? '取消获取' : '取消测试'),
      );
    }
    if (_needsProbe) {
      if (!_probeFailed) return null;
      return OutlinedButton(
        onPressed: _writing ? null : _write,
        child: const Text('仍直接保存'),
      );
    }
    return OutlinedButton(
      onPressed: _writing ? null : () => _probeConnection(),
      child: Text(_probe == null ? '检测连接' : '重新检测'),
    );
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
      primary: _primaryAction(),
      secondary: _secondaryAction(),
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

  Widget _section(String title, List<Widget> fields) => Card(
    margin: const EdgeInsets.only(bottom: 12),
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

  Widget _deepSeekRecommendation() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final applied = _isDeepSeekPresetApplied;
    return Card(
      key: const ValueKey('ai-deepseek-recommendation'),
      margin: const EdgeInsets.only(bottom: 12),
      color: Color.alphaBlend(
        colors.primary.withValues(alpha: .06),
        colors.surface,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
        side: BorderSide(color: colors.primary.withValues(alpha: .28)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.auto_awesome_outlined,
                  size: 18,
                  color: colors.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '推荐使用 DeepSeek 服务',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.onSurface,
                    ),
                  ),
                ),
                TextButton(
                  key: const ValueKey('ai-recommend-deepseek-dismiss'),
                  style: TextButton.styleFrom(
                    foregroundColor: colors.onSurfaceVariant,
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () =>
                      setState(() => _dismissedRecommendation = true),
                  child: const Text('忽略'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '还没有模型接口？前往 https://platform.deepseek.com 创建 API 密钥，一键填入配置后粘贴密钥并获取模型列表即可使用。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  key: const ValueKey('ai-recommend-deepseek-fill'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  onPressed: _writing ? null : _applyDeepSeekPreset,
                  icon: Icon(
                    applied ? Icons.check : Icons.bolt_outlined,
                    size: 18,
                  ),
                  label: Text(applied ? '已填入配置' : '一键填入配置'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('ai-recommend-deepseek-open'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    side: BorderSide(
                      color: colors.primary.withValues(alpha: .35),
                    ),
                  ),
                  onPressed: _openDeepSeekPlatform,
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: const Text('打开 DeepSeek 平台'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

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
      if (widget.profile == null && !_dismissedRecommendation)
        _deepSeekRecommendation(),
      _section('连接配置', [
        TextField(
          controller: _address,
          focusNode: _addressFocus,
          enabled: !_writing,
          keyboardType: TextInputType.url,
          autocorrect: false,
          textInputAction: TextInputAction.next,
          onChanged: (_) => setState(() {
            _changed(_address);
            if (_autoFilledName &&
                !sameAiRecipient(
                  _url,
                  AiProviderPreset.deepSeek.baseUrl,
                  protocol: _effectiveProtocol,
                )) {
              _name.clear();
              _autoFilledName = false;
            }
          }),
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
    final selectedValue = _protocolLocked ? _protocol : null;
    return KeyedSubtree(
      key: const ValueKey('ai-protocol-selector'),
      child: DropdownButtonFormField<AiProtocol?>(
        key: ValueKey(selectedValue),
        isExpanded: true,
        initialValue: selectedValue,
        decoration: InputDecoration(
          labelText: '接口协议',
          helperText: selectedValue == null ? '优先 OpenAI Responses，按需回退' : null,
        ),
        items: [
          const DropdownMenuItem<AiProtocol?>(value: null, child: Text('自动探测')),
          for (final value in AiProtocol.values)
            DropdownMenuItem<AiProtocol?>(
              value: value,
              child: Text(value.label),
            ),
        ],
        onChanged: _writing ? null : _selectProtocol,
      ),
    );
  }

  Widget _nameField() => TextField(
    controller: _name,
    enabled: !_writing,
    textInputAction: TextInputAction.next,
    onChanged: (_) => setState(() {
      _autoFilledName = false;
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
          onPressed: _busy ? null : _fetchModels,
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
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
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
