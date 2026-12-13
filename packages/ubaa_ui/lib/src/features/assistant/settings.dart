import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../common/section.dart';
import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/form_page.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/feedback.dart';
import '../../shared/loading.dart';
import '../../theme.dart';
import 'memories.dart';
import 'settings_editor.dart';
import 'sync.dart';

/// 由入口直接打开；完成后由原入口决定进入聊天还是返回当前对话。
class AiSetupPage extends StatefulWidget {
  const AiSetupPage({required this.service, super.key});
  final AiService service;

  @override
  State<AiSetupPage> createState() => _AiSetupPageState();
}

class _AiSetupPageState extends State<AiSetupPage> {
  final _scope = ValueNotifier(0);

  @override
  void didUpdateWidget(AiSetupPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service)) _scope.value++;
  }

  @override
  void dispose() {
    _scope.value++;
    _scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => UiScopeBoundary(
    generation: _scope,
    child: AiSettingsEditor(
      service: widget.service,
      generation: _scope,
      firstQuestion: true,
    ),
  );
}

class AiSettingsPage extends StatefulWidget {
  const AiSettingsPage({
    required this.service,
    this.courseHub,
    this.onClearing,
    this.onSync,
    this.initialSection,
    super.key,
  });
  final AiGuideCommand? initialSection;
  final VoidCallback? onClearing;
  final VoidCallback? onSync;
  final AiService service;
  final CourseHubSnapshot Function()? courseHub;

  @override
  State<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends State<AiSettingsPage> {
  final _scope = ValueNotifier(0);
  late Future<List<AiModelProfile>> _profiles = widget.service.profiles();
  String? _selecting;
  bool _clearing = false;
  String? _clearStatus;

  @override
  void initState() {
    super.initState();
    final section = widget.initialSection, service = widget.service;
    if (section == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !identical(widget.service, service) ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      if (section == AiGuideCommand.syncSettings) _sync();
      if (section == AiGuideCommand.memories) _memories();
    });
  }

  @override
  void didUpdateWidget(AiSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      _scope.value++;
      _selecting = null;
      _clearing = false;
      _clearStatus = null;
      _profiles = widget.service.profiles();
    }
  }

  @override
  void dispose() {
    _scope.value++;
    _scope.dispose();
    super.dispose();
  }

  void _reload() {
    final profiles = widget.service.profiles();
    setState(() {
      _profiles = profiles;
    });
  }

  Future<void> _clearLocalData() async {
    final service = widget.service;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => UiScopeBoundary(
        generation: _scope,
        child: AlertDialog(
          title: const Text('清除本机 AI 数据？'),
          scrollable: true,
          content: const Text(
            '将删除当前账号在此设备上的全部对话、个人记忆、模型服务配置和 API 密钥，并关闭个人记忆、停用助手同步。云盘快照会保留。此操作无法撤销。\n\n不退出账号，不删除日程、同步密钥或服务商已收到的数据。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              style: uiDangerButtonStyle(context),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认清除'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true ||
        !mounted ||
        service != widget.service ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() {
      _clearing = true;
      _clearStatus = null;
    });
    widget.onClearing?.call();
    try {
      await service.clearLocalData();
      if (mounted && service == widget.service) _clearStatus = '本机 AI 数据已清除';
    } on Object {
      if (mounted && service == widget.service) {
        _clearStatus = '本机 AI 数据未全部清除，请检查账号和安全存储后重试。';
      }
    } finally {
      if (mounted && service == widget.service) {
        _clearing = false;
        _reload();
      }
    }
  }

  Widget _clearTile() => ListTile(
    leading: const Icon(Icons.delete_sweep_outlined),
    title: const Text('清除本机 AI 数据'),
    subtitle: Text(_clearStatus ?? '仅清除当前账号的模型配置、对话和记忆'),
    onTap: _selecting == null ? _clearLocalData : null,
  );

  void _sync() {
    final service = widget.service;
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => UiScopeBoundary(
          generation: _scope,
          child: AiSyncPage(
            service: service.sync,
            generation: _scope,
            onClearing: widget.onClearing,
            onSync: widget.onSync,
            clearLocalData: () async {
              try {
                await service.clearLocalData();
              } finally {
                if (mounted && widget.service == service) _reload();
              }
            },
          ),
        ),
      ),
    );
  }

  void _memories() {
    final memories = widget.service.memories;
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => UiScopeBoundary(
          generation: _scope,
          child: AiMemoriesPage(
            service: memories,
            generation: _scope,
            courseHub: widget.courseHub,
          ),
        ),
      ),
    );
  }

  Future<void> _edit([AiModelProfile? profile, bool current = false]) async {
    final service = widget.service;
    await showUiPage<bool>(
      context,
      builder: (_) => UiScopeBoundary(
        generation: _scope,
        child: AiSettingsEditor(
          generation: _scope,
          service: service,
          profile: profile,
          current: current,
        ),
      ),
    );
    // 即使未保存编辑，已存连接的能力也可能因手动测试而变化。
    if (mounted &&
        service == widget.service &&
        ModalRoute.isCurrentOf(context) == true) {
      _reload();
    }
  }

  Future<void> _select(String id) async {
    if (_selecting != null) return;
    final service = widget.service;
    setState(() => _selecting = id);
    try {
      await service.select(id);
      if (mounted && service == widget.service) _reload();
    } on Object catch (error) {
      if (!mounted || service != widget.service) return;
      UbaaFeedback.show(
        context,
        error is AiException ? error.message : '切换服务失败，请重试',
        kind: UbaaFeedbackKind.error,
      );
    } finally {
      if (mounted && service == widget.service) {
        setState(() => _selecting = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_clearing,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('模型服务'),
        actions: [
          TextButton.icon(
            onPressed: _clearing ? null : _memories,
            icon: const Icon(Icons.bookmarks_outlined),
            label: const Text('个人记忆'),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: FutureBuilder<List<AiModelProfile>>(
              future: _profiles,
              builder: (context, snapshot) {
                if (_clearing ||
                    snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: LoadingPlaceholder());
                }
                if (snapshot.error case final error?) {
                  return ListView(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.error_outline),
                        title: Text(
                          error is AiException ? error.message : '无法读取模型服务',
                        ),
                        trailing: TextButton(
                          onPressed: _reload,
                          child: const Text('重试'),
                        ),
                      ),
                      _clearTile(),
                    ],
                  );
                }
                return _list(snapshot.requireData);
              },
            ),
          ),
        ),
      ),
    ),
  );

  Widget _list(List<AiModelProfile> items) => ListView(
    padding: EdgeInsets.all(
      UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width),
    ),
    children: [
      ListTile(
        leading: const Icon(Icons.cloud_sync_outlined),
        title: const Text('助手加密同步'),
        trailing: const Icon(Icons.chevron_right),
        onTap: _sync,
      ),
      UiSectionHeader(
        title: items.isEmpty ? '还没有模型服务' : '选择服务',
        subtitle: items.isEmpty
            ? '选择服务商或填写兼容地址，本机模型可以免密钥。'
            : '点选即可切换。每个服务单独管理资料和办理权限。',
        trailing: FilledButton.tonalIcon(
          onPressed: _selecting == null ? () => _edit() : null,
          icon: const Icon(Icons.add),
          label: const Text('添加服务'),
        ),
      ),
      if (items.isNotEmpty)
        Card(
          child: Column(
            children: [
              for (final (index, item) in items.indexed) ...[
                if (index != 0) const Divider(height: 1),
                _tile(item, index == 0),
              ],
            ],
          ),
        ),
      _clearTile(),
    ],
  );

  Widget _tile(AiModelProfile item, bool current) {
    final host = Uri.tryParse(item.baseUrl)?.host ?? '';
    final status = [
      if (current) '当前使用',
      if (item.probe?.nonStreaming == true) '普通模式',
      if (item.probe?.tools == false) '工具调用未通过',
      item.automaticRenewal ? '单本自动续借' : '逐笔确认',
      if (item.fullAccess) '旧版单笔办理已授权',
      if (item.campusAccess) '旧版查询已授权',
    ];
    return ListTile(
      selected: current,
      leading: _selecting == item.id
          ? const LoadingGlyph()
          : Icon(current ? Icons.check_circle : Icons.circle_outlined),
      title: Text(item.name),
      subtitle: Text('${item.model} · $host\n${status.join(' · ')}'),
      isThreeLine: true,
      onTap: current || _selecting != null ? null : () => _select(item.id),
      trailing: IconButton(
        tooltip: '编辑服务',
        icon: const Icon(Icons.edit_outlined),
        onPressed: _selecting == null ? () => _edit(item, current) : null,
      ),
    );
  }
}
