import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:ubaa_app/domain.dart';

import '../../../services/assistant.dart' show AccountAssistant;
import '../../common/search_field.dart';
import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/layout/sub_page_scaffold.dart';
import '../../shared/loading.dart';
import '../../theme.dart';
import '../cloud_sync/format.dart' show CloudSyncWeakBanner;
import '../cloud_sync/scope.dart' show CloudSyncScope;

/// 返回空结果表示取消。
typedef AiHistorySelection = ({AiConversation conversation, AiPreview preview});

class AiHistoryPage extends StatefulWidget {
  const AiHistoryPage({
    required this.service,
    required this.generation,
    required this.currentId,
    required this.onCurrentChanged,
    this.services = const {},
    super.key,
  });

  final ValueListenable<int> generation;
  final AiService service;
  final Map<String, String> services;
  final String? currentId;
  final ValueChanged<AiConversation?> onCurrentChanged;

  @override
  State<AiHistoryPage> createState() => _AiHistoryPageState();
}

enum _Menu { rename, delete }

class _AiHistoryPageState extends State<AiHistoryPage> {
  final _search = TextEditingController();
  bool _showSearch = false;
  int _searchId = 0;
  bool _searching = false;
  Set<String>? _hits;
  String? _searchError;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _resetSearch() {
    _searchId++;
    _searching = false;
    _hits = null;
    _searchError = null;
  }

  String get _query => _search.text.trim().toLowerCase();

  // 提交后仅接收匹配的会话 ID。换词、离页或删除时丢弃旧结果。
  Future<void> _searchMessages() async {
    final query = _query;
    if (query.isEmpty || _busy || _searching) return;
    final id = ++_searchId;
    final service = widget.service;
    bool current() => mounted && id == _searchId && widget.service == service;
    setState(() {
      _hits = null;
      _searching = true;
      _searchError = null;
    });
    try {
      final ids = await service.searchMessages(query);
      if (current()) _hits = ids.toSet();
    } on Object {
      if (current()) _searchError = '未能搜索全部消息，当前仅显示标题匹配项。';
    } finally {
      if (current()) setState(() => _searching = false);
    }
  }

  Widget _searchBar() {
    final gutter = UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width);
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, 8, gutter, 4),
      child: Row(
        children: [
          Expanded(
            child: UiSearchField(
              controller: _search,
              hintText: '搜标题，提交后也搜消息',
              enabled: !_busy,
              onChanged: (_) => setState(_resetSearch),
              onSubmitted: (_) => _searchMessages(),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: '搜索消息正文',
            icon: const Icon(Icons.manage_search),
            onPressed: _query.isEmpty || _busy || _searching
                ? null
                : _searchMessages,
          ),
        ],
      ),
    );
  }

  final _date = DateFormat('yyyy-MM-dd HH:mm');
  List<AiConversation>? _items;
  bool _busy = false;
  bool _writing = false;
  AiConversation? _restoring;
  String? _error;
  String? _chunkNotice;
  bool _loadingChunks = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool get _current => mounted && ModalRoute.of(context)?.isCurrent == true;

  Future<void> _run(
    Future<void> Function() action, {
    bool writing = false,
    AiConversation? restoring,
  }) async {
    if (_busy) return;
    setState(() {
      if (writing || _searching) _resetSearch();
      _busy = true;
      _writing = writing;
      _restoring = restoring;
      _error = null;
    });
    try {
      await action();
    } on Object catch (error) {
      _error = error is AiException ? error.message : '无法访问历史对话，请重试';
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _writing = false;
        });
      }
    }
  }

  void _load() => _run(() async {
    _items = await widget.service.conversations();
  });

  void _open(AiConversation item) => _run(() async {
    final service = widget.service;
    final cloudSync = CloudSyncScope.maybeOf(context);
    var lockedNotice = false;
    if (service is AccountAssistant) {
      var hasMissing = false;
      try {
        hasMissing = await service.hasUndownloadedChunks(item.id);
      } on Object {
        hasMissing = false;
      }
      if (!mounted) return;
      if (hasMissing) {
        final snapshot = cloudSync?.value;
        final needsUnlock =
            cloudSync != null &&
            snapshot != null &&
            snapshot.masterEnabled &&
            !snapshot.vaultUnlocked &&
            (snapshot.vaultIdentity != null ||
                (snapshot.domains[SyncDomain.aiHistory]?.enabled ?? false));
        if (needsUnlock) {
          lockedNotice = true;
          setState(() => _chunkNotice = '输入同步口令以加载跨端历史');
        } else if (cloudSync != null && snapshot?.vaultUnlocked == true) {
          setState(() {
            _loadingChunks = true;
            _chunkNotice = null;
          });
          try {
            await cloudSync.fetchConversationChunks(item.id);
          } finally {
            if (mounted) setState(() => _loadingChunks = false);
          }
        }
      }
    }
    if (!lockedNotice && mounted && _chunkNotice != null) {
      setState(() => _chunkNotice = null);
    }
    final messages = await service.messages(item.id);
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop<AiHistorySelection>(context, (
        conversation: item,
        preview: messages,
      ));
    }
  }, restoring: item);

  Future<void> _rename(AiConversation item) async {
    var text = item.title;
    final title = await showDialog<String>(
      context: context,
      builder: (context) => UiScopeBoundary(
        generation: widget.generation,
        child: StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: const Text('重命名对话'),
            content: TextFormField(
              initialValue: item.title,
              autofocus: true,
              decoration: const InputDecoration(labelText: '对话标题'),
              onChanged: (value) => update(() => text = value.trim()),
              onFieldSubmitted: (_) {
                if (text.isNotEmpty) Navigator.pop(context, text);
              },
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: text.isEmpty
                    ? null
                    : () => Navigator.pop(context, text),
                child: const Text('保存'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!_current || title == null || title == item.title) return;
    await _run(() async {
      await widget.service.renameConversation(item.id, title);
      if (!mounted) return;
      final renamed = AiConversation(
        id: item.id,
        title: title,
        updatedAt: item.updatedAt,
        serviceId: item.serviceId,
      );
      _items = [for (final old in _items!) old.id == item.id ? renamed : old];
      if (widget.currentId == item.id) widget.onCurrentChanged(renamed);
    }, writing: true);
  }

  Future<void> _delete([AiConversation? item]) async {
    final confirmed = await uiConfirmIrreversible(
      context,
      generation: widget.generation,
      title: item == null ? '清空历史对话？' : '删除对话？',
      message: item == null
          ? '将删除当前账号的全部本机对话。此操作无法撤销。'
          : '将删除「${item.title}」及其全部消息。此操作无法撤销。',
      action: item == null ? '确认清空' : '确认删除',
      danger: true,
    );
    if (!_current || !confirmed) return;
    await _run(() async {
      if (item == null) {
        await widget.service.clearConversations();
      } else {
        await widget.service.deleteConversation(item.id);
      }
      if (!mounted) return;
      _items = item == null
          ? []
          : _items!.where((old) => old.id != item.id).toList();
      if (widget.currentId != null &&
          (item == null || widget.currentId == item.id)) {
        widget.onCurrentChanged(null);
      }
    }, writing: true);
  }

  @override
  Widget build(BuildContext context) {
    final query = _query;
    final items = query.isEmpty
        ? _items
        : _items
              ?.where(
                (item) =>
                    item.title.toLowerCase().contains(query) ||
                    (_hits?.contains(item.id) ?? false),
              )
              .toList();
    final wide = MediaQuery.sizeOf(context).width >= 600;
    return PopScope(
      canPop: !_writing,
      child: UiSubPageScaffold(
        appBar: AppBar(
          toolbarHeight: UbaaTheme.appBarHeight(wide),
          titleSpacing: 4,
          automaticallyImplyLeading: !_writing,
          title: const Text('历史对话'),
          actions: [
            if (_items?.isNotEmpty == true || _showSearch)
              IconButton(
                tooltip: _showSearch ? '关闭搜索' : '搜索历史',
                icon: Icon(_showSearch ? Icons.close : Icons.search),
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        _showSearch = !_showSearch;
                        _search.clear();
                        _resetSearch();
                      }),
              ),
            if (items != null && items.isNotEmpty && !_showSearch)
              IconButton(
                tooltip: '清空历史',
                icon: const Icon(Icons.delete_sweep_outlined),
                onPressed: _busy ? null : () => _delete(),
              ),
          ],
        ),
        maxWidth: UbaaTheme.narrowPageMaxWidth,
        body: Column(
          children: [
            if (_showSearch) _searchBar(),
            if (_searchError case final warning?)
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: UbaaTheme.pagePadding(
                    MediaQuery.sizeOf(context).width,
                  ),
                  vertical: 4,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    warning,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            if (_loadingChunks)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Row(
                  children: [
                    LoadingGlyph(dimension: 14),
                    SizedBox(width: 8),
                    Text('正在从云端加载跨端历史…'),
                  ],
                ),
              ),
            if (_chunkNotice case final note?)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width),
                  4,
                  UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width),
                  4,
                ),
                child: CloudSyncWeakBanner(
                  icon: Icons.lock_outline,
                  warning: true,
                  message: note,
                  actionLabel: '去解锁',
                  onTap: () => CloudSyncScope.openPage(context),
                ),
              ),
            if (_error case final message?) _failure(message),
            if (items == null && (_busy || _searching))
              const Expanded(child: LoadingPlaceholder()),
            if (items != null && items.isEmpty && !_searching)
              Expanded(
                child: Center(
                  child: Text(
                    query.isEmpty
                        ? '还没有历史对话'
                        : _hits == null
                        ? '没有匹配的标题'
                        : '没有匹配的对话',
                  ),
                ),
              ),
            if (items != null && items.isNotEmpty)
              Expanded(
                child: Stack(
                  children: [
                    ListView.separated(
                      padding: EdgeInsets.all(
                        UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width),
                      ),
                      itemCount: items.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, index) => _tile(items[index]),
                    ),
                    if (_busy || _searching)
                      const Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: LoadingPlaceholder(
                          compact: true,
                          padding: EdgeInsets.zero,
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _failure(String message) => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      children: [
        Text(
          message,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
        Wrap(
          spacing: 8,
          children: [
            if (_restoring case final item?)
              TextButton(onPressed: () => _open(item), child: const Text('重试'))
            else
              TextButton(
                onPressed: _load,
                child: Text(_items == null ? '重试' : '刷新列表'),
              ),
          ],
        ),
      ],
    ),
  );

  Widget _tile(AiConversation item) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final selected = item.id == widget.currentId;
    final subtitle = [
      _date.format(item.updatedAt.toLocal()),
      if (item.serviceId.isEmpty)
        '未绑定服务'
      else
        widget.services[item.serviceId] ?? '原服务不可用',
    ].join(' · ');
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: selected ? colors.primary : colors.outlineVariant,
        ),
      ),
      color: selected
          ? Color.alphaBlend(
              colors.primary.withValues(alpha: .06),
              colors.surface,
            )
          : colors.surfaceContainerLow,
      child: InkWell(
        onTap: _busy ? null : () => _open(item),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                Icons.chat_bubble_outline,
                size: 20,
                color: selected ? colors.primary : colors.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: selected ? colors.primary : colors.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<_Menu>(
                enabled: !_busy,
                tooltip: '会话操作',
                onSelected: (choice) => switch (choice) {
                  _Menu.rename => _rename(item),
                  _Menu.delete => _delete(item),
                },
                itemBuilder: (context) => [
                  for (final action in _Menu.values)
                    PopupMenuItem(
                      value: action,
                      child: UiScopeBoundary(
                        generation: widget.generation,
                        child: Row(
                          children: [
                            Icon(
                              action == _Menu.rename
                                  ? Icons.edit_outlined
                                  : Icons.delete_outline,
                              size: 18,
                            ),
                            const SizedBox(width: 12),
                            Text(action == _Menu.rename ? '重命名' : '删除'),
                          ],
                        ),
                      ),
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
