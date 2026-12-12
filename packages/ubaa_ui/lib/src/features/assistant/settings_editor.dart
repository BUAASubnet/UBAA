import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/form_page.dart';

class AiSettingsEditor extends StatefulWidget {
  const AiSettingsEditor({
    required this.service,
    this.profile,
    this.current = false,
    super.key,
  });
  final AiService service;
  final AiModelProfile? profile;
  final bool current;

  @override
  State<AiSettingsEditor> createState() => _AiSettingsEditorState();
}

const _campusNotice =
    '普通和临时对话中，按需向当前模型服务发送课程、考试或作业名称、时间、地点、空闲时段、空教室和数据完整性。自建事项标题和本机资料卡片不发送。可随时关闭并保存，切换服务、更换地址或模型会重置。';
const _accessNotice =
    '对于你明确要求的任务，助手可自动执行写入，无需逐条确认。授权持续有效，可随时改回「逐条确认」撤销。从通知导入仍须确认。办理学校业务仍需选择目标，提交文件作业和永久删除等操作仍须确认。';

enum _Action { test, save, delete }

class _AiSettingsEditorState extends State<AiSettingsEditor> {
  late final _name = TextEditingController(text: widget.profile?.name);
  late final _address = TextEditingController(text: widget.profile?.baseUrl);
  late final _model = TextEditingController(text: widget.profile?.model);
  final _key = TextEditingController();
  late bool _fullAccess = widget.profile?.fullAccess ?? false;
  late bool _campusAccess =
      widget.current && widget.profile?.campusAccess == true;
  _Action? _action;
  String? _error;
  bool _tested = false;

  bool get _busy => _action != null;
  bool get _changedAddress =>
      widget.profile != null && _address.text.trim() != widget.profile!.baseUrl;

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    _model.dispose();
    _key.dispose();
    super.dispose();
  }

  void _changed(String _) => setState(() {
    _tested = false;
    _error = null;
  });

  void _addressChanged(String value) {
    // 已输入的密钥和授权只属于原地址。
    _key.clear();
    _fullAccess = false;
    _campusAccess = false;
    _changed(value);
  }

  AiModelProfile? _readProfile() {
    final address = _address.text.trim();
    final uri = Uri.tryParse(address);
    String? message;
    if (_name.text.trim().isEmpty) {
      message = '请输入服务名称';
    } else if (uri == null ||
        !uri.isScheme('https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      message = '请输入 HTTPS 服务地址，不要包含账号、密钥或查询参数';
    } else if (_model.text.trim().isEmpty) {
      message = '请输入模型名称';
    } else if (_key.text.trim().isEmpty &&
        (widget.profile == null || _changedAddress)) {
      message = _changedAddress ? '服务地址已更改，请重新输入 API 密钥' : '请输入 API 密钥';
    }
    if (message != null) {
      setState(() => _error = message);
      return null;
    }
    return AiModelProfile(
      id: widget.profile?.id ?? '',
      name: _name.text.trim(),
      baseUrl: address,
      model: _model.text.trim(),
      fullAccess: _fullAccess,
      campusAccess:
          _campusAccess &&
          !_changedAddress &&
          widget.profile?.model == _model.text.trim(),
    );
  }

  Future<bool> _confirmSave(AiModelProfile profile) {
    final recipient = Uri.parse(profile.baseUrl).authority;
    return uiConfirmIrreversible(
      context,
      title: '允许向此服务发送数据？',
      message:
          '使用助手时，你的输入和完成任务所需的上下文（普通对话包括最近最多 10 轮完整问答）将发送给 $recipient。请确认你信任该服务。\n\n'
          '${_changedAddress ? '更换地址会重置操作权限，保留本机历史对话。向新服务发送历史消息前会另行征求同意。\n\n' : ''}'
          '${profile.campusAccess ? '持续允许校园查询：$_campusNotice\n\n' : ''}'
          '${profile.fullAccess ? '全部权限：$_accessNotice' : '逐条确认：每次写入前，助手都会先征求你的同意。'}',
      action: '同意并保存',
    );
  }

  Future<void> _submit(_Action action) async {
    if (_busy) return;
    final profile = action == _Action.delete ? widget.profile : _readProfile();
    if (profile == null) return;
    final key = _key.text.trim();
    setState(() {
      _action = action;
      _error = null;
      _tested = false;
    });
    try {
      switch (action) {
        case _Action.test:
          await widget.service.test(profile, key.isEmpty ? null : key);
          _tested = true;
          return;
        case _Action.save:
          if (widget.profile == null ||
              _changedAddress ||
              profile.campusAccess ||
              (profile.fullAccess && !widget.profile!.fullAccess)) {
            if (!await _confirmSave(profile) || !mounted) return;
          }
          await widget.service.save(profile, key.isEmpty ? null : key);
        case _Action.delete:
          final confirmed = await uiConfirmIrreversible(
            context,
            title: '删除模型服务？',
            message: '将删除「${profile.name}」的配置和 API 密钥，保留本机历史对话。此操作无法撤销。',
            action: '确认删除',
            danger: true,
          );
          if (!confirmed || !mounted) return;
          await widget.service.delete(profile.id);
      }
      if (mounted) Navigator.pop(context, true);
    } on AiException catch (error) {
      _error = error.message;
    } on Object {
      _error = switch (action) {
        _Action.test => '测试连接失败，请重试',
        _Action.save => '保存失败，请重试',
        _Action.delete => '删除失败，请重试',
      };
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: UiFormScaffold(
      title: widget.profile == null ? '添加服务' : '编辑服务',
      canClose: !_busy,
      error: _error,
      primary: FilledButton(
        onPressed: _busy ? null : () => _submit(_Action.save),
        child: Text(_action == _Action.save ? '保存中…' : '保存'),
      ),
      secondary: OutlinedButton(
        onPressed: _busy || _tested ? null : () => _submit(_Action.test),
        child: Text(
          _action == _Action.test
              ? '测试中…'
              : _tested
              ? '连接成功'
              : '测试连接',
        ),
      ),
      children: [
        _connection(),
        _permissions(),
        if (widget.current)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('持续允许校园查询'),
            subtitle: const Text(_campusNotice),
            value:
                _campusAccess &&
                !_changedAddress &&
                widget.profile?.model == _model.text.trim(),
            onChanged:
                _busy ||
                    _changedAddress ||
                    widget.profile?.model != _model.text.trim()
                ? null
                : (value) => setState(() => _campusAccess = value),
          ),
        if (widget.profile != null)
          TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: _busy ? null : () => _submit(_Action.delete),
            icon: const Icon(Icons.delete_outline),
            label: Text(_action == _Action.delete ? '删除中…' : '删除服务'),
          ),
      ],
    ),
  );

  Widget _connection() => UiFormSection(
    title: '连接信息',
    description: '点击「测试连接」只会向填写的服务发送一段合成文本，不会发送你的日程或对话。',
    children: [
      TextField(
        controller: _name,
        enabled: !_busy,
        onChanged: _changed,
        textInputAction: TextInputAction.next,
        decoration: const InputDecoration(
          labelText: '服务名称',
          hintText: '方便自己辨认的名称',
        ),
      ),
      const SizedBox(height: 16),
      TextField(
        controller: _address,
        enabled: !_busy,
        onChanged: _addressChanged,
        keyboardType: TextInputType.url,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.next,
        decoration: const InputDecoration(
          labelText: '服务地址',
          hintText: 'https://example.org/v1',
        ),
      ),
      const SizedBox(height: 16),
      TextField(
        controller: _model,
        enabled: !_busy,
        onChanged: _changed,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.next,
        decoration: const InputDecoration(
          labelText: '模型名称',
          hintText: '填写服务商提供的模型标识',
        ),
      ),
      const SizedBox(height: 16),
      TextField(
        controller: _key,
        enabled: !_busy,
        onChanged: _changed,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        autofillHints: null,
        decoration: InputDecoration(
          labelText: 'API 密钥',
          helperMaxLines: 3,
          helperText: widget.profile == null
              ? null
              : _changedAddress
              ? '地址已更改，请重新输入密钥。写入权限已重置为逐条确认。'
              : '留空则保留原密钥',
        ),
      ),
    ],
  );

  Widget _permissions() => UiFormSection(
    title: '写入权限',
    children: [
      RadioGroup<bool>(
        groupValue: _fullAccess,
        onChanged: (value) => setState(() => _fullAccess = value == true),
        child: Column(
          children: [
            RadioListTile<bool>(
              contentPadding: EdgeInsets.zero,
              value: false,
              enabled: !_busy,
              title: const Text('逐条确认'),
              subtitle: const Text('每次写入前，助手都会先征求你的同意。'),
            ),
            RadioListTile<bool>(
              contentPadding: EdgeInsets.zero,
              value: true,
              enabled: !_busy && !_changedAddress,
              title: const Text('全部权限'),
              subtitle: const Text(_accessNotice),
            ),
          ],
        ),
      ),
    ],
  );
}
