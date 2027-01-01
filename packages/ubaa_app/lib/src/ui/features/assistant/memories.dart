import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/search_field.dart';
import '../../common/state_panel.dart';
import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/form_page.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/layout/sub_page_scaffold.dart';
import '../../shared/loading.dart';
import '../../theme.dart';
import '../cloud_sync/format.dart' show CloudSyncWeakBanner;
import '../cloud_sync/scope.dart' show CloudSyncScope;
import 'memory_editor.dart';

class AiMemoriesPage extends StatefulWidget {
  const AiMemoriesPage({
    required this.service,
    required this.generation,
    super.key,
  });
  final AiMemoryService service;
  final ValueListenable<int> generation;
  @override
  State<AiMemoriesPage> createState() => _AiMemoriesPageState();
}

class _AiMemoriesPageState extends State<AiMemoriesPage> {
  final _search = TextEditingController();
  bool _showSearch = false;
  ({AiMemory item, bool deleted})? _undoable;

  @override
  void dispose() {
    if (widget.service case final Listenable service)
      service.removeListener(_reload);
    _search.dispose();
    super.dispose();
  }

  List<AiMemory>? _items;
  String? _error;
  UiError? _errorDetail;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.service case final Listenable service)
      service.addListener(_reload);
    _reload();
  }

  Future<void> _reload([
    Future<void> Function()? write,
    String? success,
  ]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _errorDetail = null;
    });
    String? completed;
    try {
      if (write != null) {
        await write();
        completed = success;
      }
      if (!mounted) return;
      final items = await widget.service.read();
      if (mounted) _items = items;
    } on Object catch (error) {
      final message = error is UiError
          ? error.message
          : error is AiException
          ? error.message
          : '无法访问个人记忆，请重试';
      _errorDetail = error is UiError ? error : null;
      _error = completed == null ? message : '$completed。$message';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool get _current => mounted && ModalRoute.isCurrentOf(context) == true;

  Future<void> _delete([AiMemory? item]) async {
    final confirmed = await uiConfirmIrreversible(
      context,
      title: item == null ? '清空个人记忆？' : '删除这条记忆？',
      message: item == null
          ? '将清空当前账号的全部个人记忆。此操作不删除历史对话，清空后无法恢复。'
          : '立即删除这条记忆，不影响其他记忆和对话。在本页可撤销最近一次删除，离开后无法恢复。',
      action: item == null ? '确认清空' : '确认删除',
      danger: true,
      scrollable: true,
      generation: widget.generation,
    );
    if (!confirmed || !_current) return;
    await _reload(() async {
      if (item == null) {
        _undoable = null;
        _search.clear();
        _showSearch = false;
        await widget.service.clear();
      } else {
        await widget.service.delete(item.id);
        if (mounted) _undoable = (item: item, deleted: true);
      }
    }, item == null ? '个人记忆已清空' : null);
  }

  Widget _undo(AiMemory old, {required bool deleted}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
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
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: [
            Icon(Icons.undo_rounded, size: 18, color: colors.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    deleted ? '已删除一条记忆' : '已修改一条记忆',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    deleted ? '撤销会把原内容重新保存为一条记忆。' : '撤销会把原内容恢复到这条记忆。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: _busy
                  ? null
                  : () => _reload(() async {
                      await widget.service.save(
                        id: deleted ? null : old.id,
                        content: old.content,
                      );
                      _undoable = null;
                    }, '已恢复记忆'),
              child: Text(deleted ? '撤销删除' : '撤销编辑'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _edit([AiMemory? item]) async {
    final saved = await showUiPage<bool>(
      context,
      builder: (_) => UiScopeBoundary(
        generation: widget.generation,
        child: AiMemoryEditor(
          generation: widget.generation,
          service: widget.service,
          item: item,
        ),
      ),
    );
    if (_current && saved == true) {
      _undoable = item == null ? null : (item: item, deleted: false);
      await _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final wide = MediaQuery.sizeOf(context).width >= 600;
    return UiSubPageScaffold(
      appBar: AppBar(
        toolbarHeight: UbaaTheme.appBarHeight(wide),
        titleSpacing: 4,
        title: const Text('个人记忆'),
        actions: [
          if (_showSearch || items?.isNotEmpty == true)
            IconButton(
              tooltip: _showSearch ? '关闭搜索' : '搜索记忆',
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      _showSearch = !_showSearch;
                      _search.clear();
                    }),
              icon: Icon(_showSearch ? Icons.close : Icons.search),
            ),
          if (items != null && items.isNotEmpty)
            IconButton(
              tooltip: '清空记忆',
              onPressed: _busy ? null : _delete,
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
        ],
      ),
      maxWidth: UbaaTheme.narrowPageMaxWidth,
      body: items == null
          ? (_error != null
                ? UiStatePanel(
                    icon: Icons.error_outline,
                    title: _error!,
                    action: '重试',
                    onAction: _reload,
                    error: _errorDetail,
                  )
                : const LoadingPlaceholder())
          : _body(items),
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
                (snapshot.domains[SyncDomain.aiMemory]?.enabled ?? false));
        if (snapshot.masterEnabled && !needsUnlock) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: CloudSyncWeakBanner(
            key: const ValueKey('ai-memories-cloud-sync-banner'),
            icon: needsUnlock ? Icons.lock_outline : Icons.cloud_sync_outlined,
            warning: needsUnlock,
            message: needsUnlock
                ? '同步口令待解锁，解锁后可同步个人记忆'
                : '开启云端同步，在手机与电脑间加密同步个人记忆',
            onTap: () => CloudSyncScope.openPage(context, service: cloudSync),
          ),
        );
      },
    );
  }

  Widget _body(List<AiMemory> all) {
    final pad = UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width);
    if (all.isEmpty && _error == null && _undoable == null && !_busy) {
      return ListView(
        padding: EdgeInsets.fromLTRB(pad, 10, pad, pad),
        children: [_cloudSyncBanner(), _emptyState()],
      );
    }
    final query = _search.text.trim().toLowerCase();
    final items = query.isEmpty
        ? all
        : all
              .where((item) => item.content.toLowerCase().contains(query))
              .toList();
    return ListView(
      padding: EdgeInsets.fromLTRB(pad, 10, pad, pad),
      children: [
        _cloudSyncBanner(),
        if (all.isNotEmpty) _summaryHeader(all.length),
        if (_showSearch)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: UiSearchField(
              controller: _search,
              hintText: '搜索记忆内容',
              onChanged: (_) => setState(() {}),
            ),
          ),
        if (_error case final message?)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: UiInlineRetry(
              message: message,
              onRetry: _reload,
              error: _errorDetail,
            ),
          ),
        if (_undoable case final undo?) _undo(undo.item, deleted: undo.deleted),
        if (_busy) const LoadingPlaceholder(compact: true),
        if (all.isNotEmpty && items.isEmpty) _noSearchMatch(),
        if (all.isEmpty) _emptyState(compact: true),
        for (final item in items) _card(item),
      ],
    );
  }

  Widget _summaryHeader(int count) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '本机记忆 · $count 条',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '按账号保存在本机，对话中自动参考和维护',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          FilledButton.tonalIcon(
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 38),
              padding: const EdgeInsets.symmetric(horizontal: 14),
            ),
            onPressed: _busy ? null : _edit,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('添加记忆'),
          ),
        ],
      ),
    );
  }

  Widget _emptyState({bool compact = false}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 24,
          vertical: compact ? 36 : 24,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: colors.primaryContainer.withValues(alpha: .7),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(
                  Icons.psychology_alt_outlined,
                  size: 28,
                  color: colors.primary,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                '还没有个人记忆',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '按账号保存在本机。你可以主动记录偏好、习惯或背景，助手也会在对话中自动参考和维护。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _busy ? null : _edit,
                icon: const Icon(Icons.add),
                label: const Text('添加记忆'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _noSearchMatch() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.search_off_rounded,
            size: 32,
            color: colors.onSurfaceVariant,
          ),
          const SizedBox(height: 10),
          Text(
            '没有匹配的记忆',
            style: theme.textTheme.titleSmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(AiMemory item) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        onTap: _busy ? null : () => _edit(item),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 10, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                item.content,
                style: theme.textTheme.bodyLarge?.copyWith(height: 1.5),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(
                    Icons.schedule_outlined,
                    size: 14,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      '更新于 ${MaterialLocalizations.of(context).formatCompactDate(item.updatedAt)}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '编辑记忆',
                    visualDensity: VisualDensity.compact,
                    color: colors.onSurfaceVariant,
                    onPressed: _busy ? null : () => _edit(item),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                  ),
                  IconButton(
                    tooltip: '删除记忆',
                    visualDensity: VisualDensity.compact,
                    color: colors.onSurfaceVariant,
                    onPressed: _busy ? null : () => _delete(item),
                    icon: const Icon(Icons.delete_outline, size: 18),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
