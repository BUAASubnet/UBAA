import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/section.dart';
import '../../shared/dialogs/form_page.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/feedback.dart';
import '../../shared/loading.dart';
import '../../theme.dart';
import 'settings_editor.dart';
import 'settings_models.dart';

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
  const AiSettingsPage({required this.service, super.key});
  final AiService service;

  @override
  State<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends State<AiSettingsPage> {
  final _scope = ValueNotifier(0);
  late Future<List<AiModelProfile>> _profiles = widget.service.profiles();
  String? _selecting;

  @override
  void didUpdateWidget(AiSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      _scope.value++;
      _selecting = null;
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

  Future<void> _edit([AiModelProfile? profile]) async {
    final service = widget.service;
    await showUiPage<bool>(
      context,
      builder: (_) => UiScopeBoundary(
        generation: _scope,
        child: AiSettingsEditor(
          generation: _scope,
          service: service,
          profile: profile,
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
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 600;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: UbaaTheme.appBarHeight(wide),
        titleSpacing: 4,
        title: const Text('模型服务'),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: FutureBuilder<List<AiModelProfile>>(
              future: _profiles,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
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
                    ],
                  );
                }
                return _list(snapshot.requireData);
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _list(List<AiModelProfile> items) => ListView(
    padding: EdgeInsets.all(
      UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width),
    ),
    children: [
      UiSectionHeader(
        title: items.isEmpty ? '还没有模型服务' : '选择服务',
        subtitle: items.isEmpty
            ? '选择服务商或填写兼容地址，本机模型可以免密钥。'
            : '点选即可切换。删除服务后，助手将停止向该服务发送资料。',
        trailing: FilledButton.tonalIcon(
          onPressed: _selecting == null ? () => _edit() : null,
          icon: const Icon(Icons.add),
          label: const Text('添加服务'),
        ),
      ),
      for (final (index, item) in items.indexed) ...[
        if (index > 0) const SizedBox(height: 10),
        _tile(item, index == 0),
      ],
    ],
  );

  Widget _tile(AiModelProfile item, bool current) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final host = Uri.tryParse(item.baseUrl)?.host ?? '';
    return Card.outlined(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: current ? colors.primary : colors.outlineVariant,
        ),
      ),
      color: current
          ? Color.alphaBlend(
              colors.primary.withValues(alpha: .06),
              colors.surface,
            )
          : colors.surfaceContainerLow,
      child: InkWell(
        onTap: current || _selecting != null ? null : () => _select(item.id),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 10, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (_selecting == item.id)
                    const LoadingGlyph()
                  else
                    Icon(
                      current
                          ? Icons.check_circle
                          : Icons.radio_button_unchecked,
                      color: current ? colors.primary : colors.onSurfaceVariant,
                      size: 21,
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      item.name,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (current) AiModelTag('当前使用', color: colors.primary),
                  IconButton(
                    tooltip: '编辑服务',
                    icon: const Icon(Icons.edit_outlined, size: 19),
                    onPressed: _selecting == null ? () => _edit(item) : null,
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '${item.model} · $host',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  AiModelTag(item.protocol.label),
                  if (item.reasoningEffort != AiReasoningEffort.auto)
                    AiModelTag('思考 · ${item.reasoningEffort.label}'),
                ],
              ),
              if (item.probe case final probe?) ...[
                const SizedBox(height: 10),
                AiCapabilityTags(probe, compact: true),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
