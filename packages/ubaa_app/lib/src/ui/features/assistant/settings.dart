import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/dialogs/form_page.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/feedback.dart';
import '../../shared/layout/sub_page_scaffold.dart';
import '../../shared/loading.dart';
import '../../theme.dart';
import '../cloud_sync/format.dart' show CloudSyncWeakBanner;
import '../cloud_sync/scope.dart' show CloudSyncScope;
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
    return FutureBuilder<List<AiModelProfile>>(
      future: _profiles,
      builder: (context, snapshot) {
        final items =
            snapshot.connectionState == ConnectionState.done &&
                !snapshot.hasError
            ? snapshot.requireData
            : null;
        return UiSubPageScaffold(
          appBar: AppBar(
            toolbarHeight: UbaaTheme.appBarHeight(wide),
            titleSpacing: 4,
            title: const Text('模型服务'),
            actions: [
              if (items != null && items.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: TextButton.icon(
                    onPressed: _selecting == null ? () => _edit() : null,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('添加服务'),
                  ),
                ),
            ],
          ),
          maxWidth: UbaaTheme.narrowPageMaxWidth,
          body: _body(snapshot),
        );
      },
    );
  }

  Widget _body(AsyncSnapshot<List<AiModelProfile>> snapshot) {
    if (snapshot.connectionState != ConnectionState.done) {
      return const LoadingPlaceholder();
    }
    if (snapshot.error case final error?) {
      return ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.error_outline),
            title: Text(error is AiException ? error.message : '无法读取模型服务'),
            trailing: TextButton(onPressed: _reload, child: const Text('重试')),
          ),
        ],
      );
    }
    final items = snapshot.requireData;
    if (items.isEmpty) return _empty();
    return _list(items);
  }

  Widget _empty() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.tune_outlined, size: 40, color: colors.primary),
            const SizedBox(height: 14),
            Text('还没有模型服务', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              '推荐使用 DeepSeek 快速上手，也可填写任意兼容接口或本机模型。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _selecting == null ? () => _edit() : null,
              icon: const Icon(Icons.add),
              label: const Text('添加服务'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cloudSyncBanner() {
    final cloudSync = CloudSyncScope.maybeOf(context);
    if (cloudSync == null) return const SizedBox.shrink();
    return ValueListenableBuilder<CloudSyncSnapshot>(
      valueListenable: cloudSync,
      builder: (context, snapshot, _) {
        final needsUnlock =
            snapshot.masterEnabled &&
            !snapshot.vaultUnlocked &&
            (snapshot.vaultIdentity != null ||
                (snapshot.domains[SyncDomain.secretsVault]?.enabled ?? false));
        if (snapshot.masterEnabled && !needsUnlock) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: CloudSyncWeakBanner(
            key: const ValueKey('ai-settings-cloud-sync-banner'),
            icon: needsUnlock ? Icons.lock_outline : Icons.cloud_sync_outlined,
            warning: needsUnlock,
            message: needsUnlock
                ? '同步口令待解锁，解锁后可跨端恢复模型配置与密钥'
                : '开启云端同步，端到端加密漫游模型配置与 API 密钥',
            onTap: () => CloudSyncScope.openPage(context, service: cloudSync),
          ),
        );
      },
    );
  }

  Widget _list(List<AiModelProfile> items) {
    final theme = Theme.of(context);
    final pad = UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width);
    return ListView(
      padding: EdgeInsets.fromLTRB(pad, 8, pad, pad),
      children: [
        _cloudSyncBanner(),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
            '点选即可切换当前服务；删除后助手将停止向该服务发送资料。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        for (final (index, item) in items.indexed) ...[
          if (index > 0) const SizedBox(height: 10),
          _tile(item, index == 0),
        ],
      ],
    );
  }

  Widget _tile(AiModelProfile item, bool current) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final host = Uri.tryParse(item.baseUrl)?.host ?? '';
    final endpointText = host.isEmpty ? item.model : '${item.model} · $host';
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: current ? colors.primary : colors.outlineVariant,
          width: current ? 1.5 : 1,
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
          padding: const EdgeInsets.fromLTRB(16, 14, 10, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: _selecting == item.id
                    ? const LoadingGlyph()
                    : Icon(
                        current
                            ? Icons.check_circle
                            : Icons.radio_button_unchecked,
                        color: current
                            ? colors.primary
                            : colors.onSurfaceVariant,
                        size: 20,
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (current) ...[
                          const SizedBox(width: 8),
                          Text(
                            '当前使用',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colors.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      endpointText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        AiModelTag(item.protocol.label),
                        if (item.reasoningEffort != AiReasoningEffort.auto)
                          AiModelTag('思考 · ${item.reasoningEffort.label}'),
                      ],
                    ),
                    if (item.probe case final probe?) ...[
                      const SizedBox(height: 8),
                      AiCapabilityTags(probe, compact: true),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: '编辑服务',
                visualDensity: VisualDensity.compact,
                color: colors.onSurfaceVariant,
                icon: const Icon(Icons.edit_outlined, size: 19),
                onPressed: _selecting == null ? () => _edit(item) : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
