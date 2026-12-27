import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/search_field.dart';
import '../../common/state_panel.dart';
import '../../shared/app_bar_slot.dart'
    show UiUtilitySyncScope, UiUtilitySyncState;
import '../../shared/create_button.dart' show ubaaPositionedCreateButton;
import '../../shared/dialogs/confirmation.dart' show uiConfirmIrreversible;
import '../../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../../shared/loading.dart' show LoadingGlyph, LoadingPlaceholder;
import '../../shared/refresh.dart' show PullToRefresh;
import '../../shared/when.dart' show uiClock;
import '../../theme.dart';
import 'access.dart';
import 'alias_dialog.dart';
import 'compose_page.dart';
import 'detail_page.dart';
import 'format.dart';

const _mailPageSize = 30;

/// 校园邮箱收件箱与文件夹页。
class MailInboxPage extends StatefulWidget {
  const MailInboxPage({
    super.key,
    required this.access,
    required this.binding,
    required this.onRebind,
    required this.onUnbind,
    this.onBindingUpdated,
    this.connecting = false,
  });

  final MailAccess access;
  final MailBindingStatus binding;
  final VoidCallback onRebind;
  final VoidCallback onUnbind;
  final ValueChanged<MailBindingStatus>? onBindingUpdated;
  final bool connecting;

  @override
  State<MailInboxPage> createState() => _MailInboxPageState();
}

class _MailInboxPageState extends State<MailInboxPage> {
  static const _syncKey = 'mail';
  final TextEditingController _search = TextEditingController();
  List<MailFolder> _folders = const [];
  String _currentFolder = 'INBOX';
  MailFolderKind _currentKind = MailFolderKind.inbox;
  String _keyword = '';
  List<MailEnvelope> _items = const [];
  int? _nextBeforeUid;
  bool _loading = true;
  bool _loadingMore = false;
  bool _refreshing = false;
  bool _isCachedSnapshot = false;
  DateTime? _snapshotFetchedAt;
  bool _bindingRevoked = false;
  UiError? _error;
  int _revision = 0;

  late MailBindingStatus _binding = widget.binding;

  @override
  void initState() {
    super.initState();
    unawaited(_initialLoad());
  }

  @override
  void didUpdateWidget(covariant MailInboxPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.binding != widget.binding) {
      _binding = widget.binding;
    }
    if (oldWidget.binding.bindingEpoch != widget.binding.bindingEpoch ||
        !identical(oldWidget.access, widget.access)) {
      _revision++;
      _bindingRevoked = false;
      _loadingMore = false;
      _refreshing = false;
      _currentFolder = 'INBOX';
      _currentKind = MailFolderKind.inbox;
      _keyword = '';
      _search.clear();
      _items = const [];
      _folders = const [];
      _nextBeforeUid = null;
      unawaited(_initialLoad());
    }
  }

  @override
  void deactivate() {
    UiUtilitySyncScope.publish(context, _syncKey, null);
    super.deactivate();
  }

  @override
  void dispose() {
    _revision++;
    _search.dispose();
    super.dispose();
  }

  MailFolder? get _activeFolderObj {
    for (final folder in _folders) {
      if (folder.name == _currentFolder) return folder;
    }
    return null;
  }

  String get _activeFolderLabel {
    final found = _activeFolderObj;
    if (found != null) return mailFolderTitle(found);
    return _currentFolder.toUpperCase() == 'INBOX' ? '收件箱' : _currentFolder;
  }

  Future<void> _initialLoad() async {
    final revision = ++_revision;
    final epoch = widget.binding.bindingEpoch;
    setState(() {
      _loading = _items.isEmpty;
      _loadingMore = false;
      _error = null;
    });

    // 1. 优先秒出本地缓存快照（仅限收件箱无搜索首屏）。
    try {
      final cachedFolders = await widget.access.service.cachedFolders(epoch);
      if (mounted && revision == _revision && cachedFolders != null) {
        setState(() {
          _folders = cachedFolders.data;
          _syncActiveFolderKind();
        });
      }
    } on Object {
      // 缓存缺失不影响联网刷新。
    }

    if (_currentFolder.toUpperCase() == 'INBOX' && _keyword.isEmpty) {
      try {
        final cached = await widget.access.service.cachedList(
          epoch,
          MailQuery(folder: _currentFolder, limit: _mailPageSize),
        );
        if (mounted && revision == _revision && cached != null) {
          setState(() {
            _items = cached.data.items;
            _nextBeforeUid = cached.data.nextBeforeUid;
            _isCachedSnapshot = true;
            _snapshotFetchedAt = cached.evidence?.fetchedAt;
            _loading = false;
          });
        }
      } on Object {
        // 缓存缺失不影响联网刷新。
      }
    }

    if (widget.connecting) {
      if (mounted && revision == _revision) setState(() => _loading = false);
      return;
    }

    // 2. 并发刷新最新文件夹与邮件列表。
    await _refreshLive(revision: revision);
  }

  void _syncActiveFolderKind() {
    for (final folder in _folders) {
      if (folder.name == _currentFolder) {
        _currentKind = folder.kind;
        return;
      }
    }
    if (_currentFolder.toUpperCase() == 'INBOX') {
      _currentKind = MailFolderKind.inbox;
    }
  }

  Future<void> _refresh() => _refreshLive();

  Future<void> _refreshLive({int? revision}) async {
    final rev = revision ?? ++_revision;
    final epoch = widget.binding.bindingEpoch;
    setState(() {
      _refreshing = true;
      _loadingMore = false;
      if (_items.isEmpty) _loading = true;
      _error = null;
    });
    try {
      final query = MailQuery(
        folder: _currentFolder,
        limit: _mailPageSize,
        keyword: _keyword.isEmpty ? null : _keyword,
      );
      final foldersFuture = widget.access.service
          .fetchFolders(epoch)
          .then<ReadResult<List<MailFolder>>?>((v) => v)
          .catchError((Object _) => null);
      final listFuture = widget.access.service.fetchList(epoch, query);

      final listResult = await listFuture;
      final foldersResult = await foldersFuture;
      if (!mounted || rev != _revision) return;
      setState(() {
        if (foldersResult != null) {
          _folders = foldersResult.data;
          _syncActiveFolderKind();
        }
        _items = listResult.data.items;
        _nextBeforeUid = listResult.data.nextBeforeUid;
        _isCachedSnapshot = false;
        _snapshotFetchedAt = listResult.evidence?.fetchedAt ?? DateTime.now();
        _bindingRevoked = false;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted || rev != _revision) return;
      await _checkIfBindingRevoked(error);
      if (!mounted || rev != _revision) return;
      setState(() => _error = mailUiError(error, '刷新邮件失败，请稍后重试'));
    } finally {
      if (mounted && rev == _revision) {
        setState(() {
          _loading = false;
          _refreshing = false;
        });
      }
    }
  }

  Future<void> _loadMore() async {
    final cursor = _nextBeforeUid;
    if (_loadingMore || _refreshing || cursor == null) return;
    final rev = _revision;
    setState(() => _loadingMore = true);
    try {
      final result = await widget.access.service.fetchList(
        widget.binding.bindingEpoch,
        MailQuery(
          folder: _currentFolder,
          beforeUid: cursor,
          limit: _mailPageSize,
          keyword: _keyword.isEmpty ? null : _keyword,
        ),
      );
      if (!mounted || rev != _revision) return;
      final seenUids = {for (final item in _items) item.target.uid};
      final appended = [
        for (final item in result.data.items)
          if (seenUids.add(item.target.uid)) item,
      ];
      setState(() {
        _items = [..._items, ...appended];
        _nextBeforeUid = appended.isEmpty ? null : result.data.nextBeforeUid;
      });
    } on Object catch (error) {
      if (!mounted || rev != _revision) return;
      await _checkIfBindingRevoked(error);
      if (!mounted || rev != _revision) return;
      final issue = mailUiError(error, '加载更多邮件失败');
      UbaaFeedback.showError(context, issue.message, issue);
    } finally {
      if (mounted && rev == _revision) setState(() => _loadingMore = false);
    }
  }

  Future<void> _checkIfBindingRevoked(Object error) async {
    if (isMailAuthFailure(error)) {
      try {
        await widget.access.clearStoredCredential?.call();
      } on Object {
        // 失效凭据本地清理失败不阻断提示重新绑定。
      }
      if (mounted) setState(() => _bindingRevoked = true);
      return;
    }
    if (error is! UiError || error.code != UbaaErrorCode.operationConflict) {
      return;
    }
    try {
      final status = await widget.access.service.bindingStatus();
      if (mounted && !status.bound) {
        setState(() => _bindingRevoked = true);
      }
    } on Object {
      // 忽略状态查询失败。
    }
  }

  void _selectFolder(MailFolder folder) {
    if (folder.name == _currentFolder && _keyword.isEmpty) return;
    setState(() {
      _currentFolder = folder.name;
      _currentKind = folder.kind;
      _keyword = '';
      _search.clear();
      _items = const [];
      _nextBeforeUid = null;
      _loadingMore = false;
      _isCachedSnapshot = false;
    });
    unawaited(_initialLoad());
  }

  Future<void> _openFolderSheet() async {
    final folders = _folders.isNotEmpty
        ? _folders
        : [
            MailFolder(
              name: _currentFolder,
              displayName: _activeFolderLabel,
              kind: _currentKind,
              unreadCount: 0,
              totalCount: _items.length,
            ),
          ];
    final selected = await showUiSheet<MailFolder>(
      context,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final colors = theme.colorScheme;
        return UiSheetBody(
          title: '选择文件夹',
          subtitle: widget.binding.email,
          children: [
            for (final folder in folders)
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
                ),
                selected: folder.name == _currentFolder,
                leading: Icon(mailFolderIcon(folder.kind)),
                title: Text(mailFolderTitle(folder)),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (folder.unreadCount > 0)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colors.primaryContainer,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${folder.unreadCount}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onPrimaryContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    if (folder.totalCount > 0) ...[
                      const SizedBox(width: 8),
                      Text(
                        '${folder.totalCount}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
                onTap: () => Navigator.pop(sheetContext, folder),
              ),
          ],
        );
      },
    );
    if (selected != null && mounted) _selectFolder(selected);
  }

  void _applySearch(String value) {
    final trimmed = value.trim();
    if (trimmed == _keyword) return;
    setState(() {
      _keyword = trimmed;
      _items = const [];
      _nextBeforeUid = null;
      _loadingMore = false;
      _isCachedSnapshot = false;
    });
    unawaited(_refreshLive());
  }

  void _searchByAddress(String address) {
    final trimmed = address.trim();
    if (trimmed.isEmpty || !mounted) return;
    _search.value = TextEditingValue(
      text: trimmed,
      selection: TextSelection.collapsed(offset: trimmed.length),
    );
    if (trimmed == _keyword) {
      unawaited(_refreshLive());
      return;
    }
    _applySearch(trimmed);
  }

  void _replaceEnvelope(MailEnvelope updated) {
    final index = _items.indexWhere(
      (item) =>
          item.target.uid == updated.target.uid &&
          item.target.folder == updated.target.folder,
    );
    if (index < 0) return;
    final next = List<MailEnvelope>.of(_items);
    next[index] = updated;
    setState(() => _items = next);
  }

  void _removeEnvelope(MailTarget target) {
    setState(() {
      _items = _items
          .where(
            (item) =>
                !(item.target.uid == target.uid &&
                    item.target.folder == target.folder),
          )
          .toList(growable: false);
    });
  }

  Future<void> _toggleSeen(MailEnvelope item) async {
    final nextSeen = !item.seen;
    try {
      await widget.access.service.setSeen(
        bindingEpoch: widget.binding.bindingEpoch,
        target: item.target,
        value: nextSeen,
      );
      if (!mounted) return;
      _replaceEnvelope(
        MailEnvelope(
          target: item.target,
          messageId: item.messageId,
          subject: item.subject,
          from: item.from,
          to: item.to,
          dateUnixSecs: item.dateUnixSecs,
          seen: nextSeen,
          flagged: item.flagged,
          hasAttachments: item.hasAttachments,
          sizeBytes: item.sizeBytes,
        ),
      );
      widget.access.onMailboxMutated?.call();
    } on Object catch (error) {
      if (!mounted) return;
      await _checkIfBindingRevoked(error);
      if (!mounted) return;
      final issue = mailUiError(error, '更新已读状态失败');
      UbaaFeedback.showError(context, issue.message, issue);
    }
  }

  Future<void> _toggleFlagged(MailEnvelope item) async {
    final nextFlagged = !item.flagged;
    try {
      await widget.access.service.setFlagged(
        bindingEpoch: widget.binding.bindingEpoch,
        target: item.target,
        value: nextFlagged,
      );
      if (!mounted) return;
      _replaceEnvelope(
        MailEnvelope(
          target: item.target,
          messageId: item.messageId,
          subject: item.subject,
          from: item.from,
          to: item.to,
          dateUnixSecs: item.dateUnixSecs,
          seen: item.seen,
          flagged: nextFlagged,
          hasAttachments: item.hasAttachments,
          sizeBytes: item.sizeBytes,
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      await _checkIfBindingRevoked(error);
      if (!mounted) return;
      final issue = mailUiError(error, '更新星标状态失败');
      UbaaFeedback.showError(context, issue.message, issue);
    }
  }

  Future<void> _moveToTrash(MailEnvelope item) async {
    if (_currentKind == MailFolderKind.trash) return;
    final confirmed = await uiConfirmIrreversible(
      context,
      title: '移至回收站？',
      message: '将把「${mailSubjectDisplay(item.subject)}」移至回收站。',
      action: '移至回收站',
      danger: true,
    );
    if (!confirmed || !mounted) return;
    try {
      final outcome = await widget.access.service.moveToTrash(
        bindingEpoch: widget.binding.bindingEpoch,
        target: item.target,
      );
      if (!mounted) return;
      switch (outcome.status) {
        case MailTrashStatus.moved:
          _removeEnvelope(item.target);
          widget.access.onMailboxMutated?.call();
          UbaaFeedback.show(context, '已移至回收站', kind: UbaaFeedbackKind.success);
        case MailTrashStatus.failedBeforeCopy:
          UbaaFeedback.show(
            context,
            '移至回收站失败，原邮件未被移动',
            kind: UbaaFeedbackKind.error,
          );
        case MailTrashStatus.partialOrUnknown:
          await showDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('移至回收站状态不确定'),
              content: const Text(
                '邮件可能已复制到回收站，但原文件夹清理未完成。请刷新邮件列表并核对原文件夹与回收站，切勿重复操作。',
              ),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('知道了'),
                ),
              ],
            ),
          );
          unawaited(_refreshLive());
      }
    } on Object catch (error) {
      if (!mounted) return;
      await _checkIfBindingRevoked(error);
      if (!mounted) return;
      final issue = mailUiError(error, '移至回收站失败');
      UbaaFeedback.showError(context, issue.message, issue);
    }
  }

  Future<void> _confirmUnbind() async {
    final confirmed = await uiConfirmIrreversible(
      context,
      title: '解绑校园邮箱？',
      message: '解绑后将清除本机保存的客户端专用密码与网页会话，不影响北航邮箱内的邮件和学校账号登录态。',
      action: '确认解绑',
      danger: true,
    );
    if (confirmed && mounted) widget.onUnbind();
  }

  void _updateBinding(MailBindingStatus updated) {
    if (!mounted) return;
    setState(() => _binding = updated);
    widget.onBindingUpdated?.call(updated);
  }

  Future<void> _openAliasDialog() async {
    await showMailAliasDialog(
      context,
      access: widget.access,
      binding: _binding,
      onChanged: _updateBinding,
    );
  }

  Future<void> _openCompose() async {
    final sent = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => MailComposePage(
          access: widget.access,
          bindingEpoch: _binding.bindingEpoch,
          binding: _binding,
          onBindingUpdated: _updateBinding,
          onBindingRevoked: () {
            if (mounted) setState(() => _bindingRevoked = true);
          },
        ),
      ),
    );
    if (sent == true && mounted) {
      unawaited(_refreshLive());
    }
  }

  Future<void> _openDetail(MailEnvelope item) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => MailDetailPage(
          access: widget.access,
          binding: _binding,
          envelope: item,
          folderKind: _currentKind,
          onEnvelopeUpdated: _replaceEnvelope,
          onRemoved: () => _removeEnvelope(item.target),
          onRefreshRequested: () {
            if (mounted) unawaited(_refreshLive());
          },
          onBindingUpdated: _updateBinding,
          onBindingRevoked: () {
            if (mounted) setState(() => _bindingRevoked = true);
          },
          onSearchAddress: _searchByAddress,
        ),
      ),
    );
  }

  String _cacheTimestampLabel() {
    final at = _snapshotFetchedAt?.toLocal();
    if (at == null) return '当前显示离线缓存快照';
    return '离线快照 · ${at.month}月${at.day}日 ${uiClock(at)}';
  }

  @override
  Widget build(BuildContext context) {
    final hasScope = UiUtilitySyncScope.hasScope(context);
    if (hasScope) {
      UiUtilitySyncScope.publish(
        context,
        _syncKey,
        UiUtilitySyncState(
          onRefresh: _refresh,
          busy: _refreshing || widget.connecting,
          updatedAt: _snapshotFetchedAt,
        ),
      );
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final activeFolder = _activeFolderObj;
    final unread = activeFolder?.unreadCount ?? 0;

    return Stack(
      children: [
        Column(
          children: [
            Padding(
              padding: UbaaTheme.pageInsets(context, top: 8, bottom: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      FilledButton.tonalIcon(
                        key: const ValueKey('mail-folder-switcher'),
                        onPressed: _openFolderSheet,
                        icon: Icon(mailFolderIcon(_currentKind), size: 18),
                        label: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_activeFolderLabel),
                            if (unread > 0) ...[
                              const SizedBox(width: 6),
                              Text(
                                '$unread',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colors.primary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                            const SizedBox(width: 2),
                            const Icon(Icons.arrow_drop_down, size: 18),
                          ],
                        ),
                      ),
                      const Spacer(),
                      if (!hasScope)
                        IconButton(
                          key: const ValueKey('mail-refresh'),
                          tooltip: '刷新',
                          onPressed: _refreshing || widget.connecting
                              ? null
                              : () => _refreshLive(),
                          icon: _refreshing
                              ? const LoadingGlyph()
                              : const Icon(Icons.refresh),
                        ),
                      PopupMenuButton<String>(
                        key: const ValueKey('mail-account-menu'),
                        tooltip: '邮箱设置',
                        onSelected: (action) {
                          if (action == 'aliases')
                            unawaited(_openAliasDialog());
                          if (action == 'rebind') widget.onRebind();
                          if (action == 'unbind') unawaited(_confirmUnbind());
                        },
                        itemBuilder: (_) => [
                          if (_binding.email case final email?)
                            PopupMenuItem<String>(
                              enabled: false,
                              child: Text(
                                _binding.aliases.isEmpty
                                    ? email
                                    : '$email（含 ${_binding.aliases.length} 个别名）',
                                style: theme.textTheme.bodySmall,
                              ),
                            ),
                          const PopupMenuItem<String>(
                            value: 'aliases',
                            child: Text('管理发件邮箱（学号 / 别名）'),
                          ),
                          const PopupMenuItem<String>(
                            value: 'rebind',
                            child: Text('重新绑定专用密码'),
                          ),
                          const PopupMenuItem<String>(
                            value: 'unbind',
                            child: Text('解绑校园邮箱'),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  UiSearchField(
                    controller: _search,
                    hintText: '搜索当前文件夹主题、发件人…',
                    onSubmitted: _applySearch,
                    onClear: () {
                      _search.clear();
                      _applySearch('');
                    },
                  ),
                  if (_isCachedSnapshot) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Icon(
                          Icons.offline_pin_outlined,
                          size: 15,
                          color: colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _cacheTimestampLabel(),
                            key: const ValueKey('mail-cached-notice'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (_bindingRevoked) ...[
                    const SizedBox(height: 8),
                    Card(
                      key: const ValueKey('mail-rebind-banner'),
                      color: colors.errorContainer,
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.all(
                          Radius.circular(UbaaTheme.cardRadius),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            Icon(
                              Icons.vpn_key_off_outlined,
                              color: colors.onErrorContainer,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '邮箱专用密码已失效，请重新绑定（不会影响学校账号登录）。',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onErrorContainer,
                                ),
                              ),
                            ),
                            TextButton(
                              style: TextButton.styleFrom(
                                foregroundColor: colors.onErrorContainer,
                              ),
                              onPressed: widget.onRebind,
                              child: const Text('重新绑定'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ] else if (_error != null && _items.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    UiInlineRetry(
                      message: _error!.message,
                      error: _error,
                      onRetry: () => _refreshLive(),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: _loading && _items.isEmpty
                  ? const LoadingPlaceholder()
                  : _error != null && _items.isEmpty && !_bindingRevoked
                  ? UiStatePanel(
                      icon: Icons.error_outline,
                      title: '无法获取邮件列表',
                      detail: _error!.message,
                      error: _error,
                      action: '重试',
                      onAction: () => _refreshLive(),
                    )
                  : _items.isEmpty
                  ? PullToRefresh(
                      onRefresh: () => _refreshLive(),
                      enabled: !widget.connecting,
                      child: ListView(
                        padding: UbaaTheme.pageInsets(context, top: 24),
                        children: [
                          UiStatePanel(
                            icon: mailFolderIcon(_currentKind),
                            title: _keyword.isNotEmpty
                                ? '没有匹配的邮件'
                                : '当前文件夹暂无邮件',
                            detail: mailImapLimitHint,
                            compact: true,
                          ),
                        ],
                      ),
                    )
                  : PullToRefresh(
                      onRefresh: () => _refreshLive(),
                      enabled: !widget.connecting,
                      child: ListView.builder(
                        padding: EdgeInsets.fromLTRB(
                          UbaaTheme.pagePadding(
                            MediaQuery.sizeOf(context).width,
                          ),
                          4,
                          UbaaTheme.pagePadding(
                            MediaQuery.sizeOf(context).width,
                          ),
                          88,
                        ),
                        itemCount: _items.length + 1,
                        itemBuilder: (context, index) {
                          if (index == _items.length) {
                            return _buildFooter(theme, colors);
                          }
                          final item = _items[index];
                          return _MailEnvelopeTile(
                            item: item,
                            isTrash: _currentKind == MailFolderKind.trash,
                            onTap: () => _openDetail(item),
                            onToggleFlagged: () => _toggleFlagged(item),
                            onToggleSeen: () => _toggleSeen(item),
                            onMoveToTrash: () => _moveToTrash(item),
                          );
                        },
                      ),
                    ),
            ),
          ],
        ),
        if (!_bindingRevoked)
          ubaaPositionedCreateButton(
            key: const ValueKey('mail-compose-fab'),
            tooltip: '写信',
            onPressed: _openCompose,
          ),
      ],
    );
  }

  Widget _buildFooter(ThemeData theme, ColorScheme colors) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Column(
      children: [
        if (_nextBeforeUid != null) ...[
          OutlinedButton(
            key: const ValueKey('mail-load-more'),
            onPressed: _loadingMore ? null : _loadMore,
            child: Text(_loadingMore ? '加载中…' : '加载更多邮件'),
          ),
          const SizedBox(height: 12),
        ],
        Text(
          mailImapLimitHint,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      ],
    ),
  );
}

class _MailEnvelopeTile extends StatelessWidget {
  const _MailEnvelopeTile({
    required this.item,
    required this.isTrash,
    required this.onTap,
    required this.onToggleFlagged,
    required this.onToggleSeen,
    required this.onMoveToTrash,
  });

  final MailEnvelope item;
  final bool isTrash;
  final VoidCallback onTap;
  final VoidCallback onToggleFlagged;
  final VoidCallback onToggleSeen;
  final VoidCallback onMoveToTrash;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final unread = !item.seen;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 6, right: 8),
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: unread ? colors.primary : Colors.transparent,
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            mailSenderSummary(item.from),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: unread
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (item.hasAttachments) ...[
                          Icon(
                            Icons.attach_file,
                            size: 15,
                            color: colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Text(
                          mailDateShort(item.dateUnixSecs),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: unread
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      mailSubjectDisplay(item.subject),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: unread ? FontWeight.w600 : null,
                        color: unread
                            ? colors.onSurface
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: item.flagged ? '取消星标' : '添加星标',
                visualDensity: VisualDensity.compact,
                onPressed: onToggleFlagged,
                icon: Icon(
                  item.flagged ? Icons.star_rounded : Icons.star_border_rounded,
                  size: 20,
                  color: item.flagged
                      ? UbaaTheme.warning(colors)
                      : colors.onSurfaceVariant,
                ),
              ),
              PopupMenuButton<String>(
                tooltip: '更多操作',
                onSelected: (action) {
                  if (action == 'seen') onToggleSeen();
                  if (action == 'flag') onToggleFlagged();
                  if (action == 'trash') onMoveToTrash();
                },
                itemBuilder: (_) => [
                  PopupMenuItem<String>(
                    value: 'seen',
                    child: Text(item.seen ? '标为未读' : '标为已读'),
                  ),
                  PopupMenuItem<String>(
                    value: 'flag',
                    child: Text(item.flagged ? '取消星标' : '添加星标'),
                  ),
                  if (!isTrash)
                    const PopupMenuItem<String>(
                      value: 'trash',
                      child: Text('移至回收站'),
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
