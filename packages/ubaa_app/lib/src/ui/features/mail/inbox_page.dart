import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../app/navigation/shell_utility.dart' show UtilityLaunchRequest;
import '../../common/chip_strip.dart';
import '../../common/search_field.dart';
import '../../common/state_panel.dart';
import '../../shared/app_bar_slot.dart'
    show UiUtilitySyncScope, UiUtilitySyncState;
import '../../shared/create_button.dart'
    show ubaaCreateButton, ubaaCreateButtonMargin;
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
    this.launchRequest,
  });

  final MailAccess access;
  final MailBindingStatus binding;
  final VoidCallback onRebind;
  final VoidCallback onUnbind;
  final ValueChanged<MailBindingStatus>? onBindingUpdated;
  final bool connecting;
  final ValueListenable<UtilityLaunchRequest?>? launchRequest;

  @override
  State<MailInboxPage> createState() => _MailInboxPageState();
}

class _MailInboxPageState extends State<MailInboxPage> {
  static const _syncKey = 'mail';
  static const _mailDetailRouteName = 'mail:detail';
  static const _mailComposeRouteName = 'mail:compose';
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
  int _handledLaunchId = 0;
  ({int uid, int bindingEpoch})? _pendingOpenTarget;

  late MailBindingStatus _binding = widget.binding;

  void _setPendingOpenUid(String? rawUid) {
    final uid = rawUid == null ? null : int.tryParse(rawUid);
    _pendingOpenTarget = uid == null
        ? null
        : (uid: uid, bindingEpoch: _binding.bindingEpoch);
  }

  @override
  void initState() {
    super.initState();
    final initial = widget.launchRequest?.value;
    if (initial != null && initial.consume()) {
      _handledLaunchId = initial.id;
      _setPendingOpenUid(initial.openUid);
    }
    widget.launchRequest?.addListener(_onLaunchRequest);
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
      _pendingOpenTarget = null;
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
    if (!identical(oldWidget.launchRequest, widget.launchRequest)) {
      oldWidget.launchRequest?.removeListener(_onLaunchRequest);
      widget.launchRequest?.addListener(_onLaunchRequest);
      _onLaunchRequest();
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
    widget.launchRequest?.removeListener(_onLaunchRequest);
    _search.dispose();
    super.dispose();
  }

  void _onLaunchRequest() {
    if (!mounted) return;
    final request = widget.launchRequest?.value;
    if (request == null ||
        request.id <= _handledLaunchId ||
        !request.consume()) {
      return;
    }
    _handledLaunchId = request.id;
    _setPendingOpenUid(request.openUid);
    var switchedToInbox = false;
    var protectedCoveringRoute = false;
    if (request.openUid != null) {
      final selfRoute = ModalRoute.of(context);
      if (selfRoute != null && !selfRoute.isCurrent) {
        // 仅弹掉可替换的邮件详情页；绝不弹掉写信/回复/转发页或弹窗，保护未保存内容。
        Navigator.of(context).popUntil((route) {
          if (identical(route, selfRoute)) return true;
          if (route.settings.name == _mailDetailRouteName) return false;
          protectedCoveringRoute = true;
          return true;
        });
      }
      if (_currentFolder.toUpperCase() != 'INBOX' || _keyword.isNotEmpty) {
        switchedToInbox = true;
        setState(() {
          _currentFolder = 'INBOX';
          _currentKind = MailFolderKind.inbox;
          _keyword = '';
          _search.clear();
          _items = const [];
          _nextBeforeUid = null;
        });
      }
    }
    if (request.forceRefresh || switchedToInbox) {
      unawaited(_refreshLive());
    } else if (!protectedCoveringRoute) {
      _tryOpenPendingUid();
    }
  }

  void _tryOpenPendingUid({bool exhaustive = false}) {
    final target = _pendingOpenTarget;
    if (!mounted || target == null) return;
    if (target.bindingEpoch != _binding.bindingEpoch) {
      _pendingOpenTarget = null;
      return;
    }
    if (_currentFolder.toUpperCase() != 'INBOX' || _keyword.isNotEmpty) {
      return;
    }
    final selfRoute = ModalRoute.of(context);
    if (selfRoute != null && !selfRoute.isCurrent) return;
    for (final item in _items) {
      if (item.target.folder.toUpperCase() == 'INBOX' &&
          item.target.uid == target.uid) {
        _pendingOpenTarget = null;
        unawaited(_openDetail(item));
        return;
      }
    }
    if (exhaustive &&
        !_isCachedSnapshot &&
        (_nextBeforeUid == null || _nextBeforeUid! <= target.uid)) {
      _pendingOpenTarget = null;
    }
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

  List<MailFolder> get _displayFolders => _folders.isNotEmpty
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
      if (mounted && revision == _revision) {
        setState(() => _loading = false);
        _tryOpenPendingUid();
      }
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
      _tryOpenPendingUid(exhaustive: true);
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
      _tryOpenPendingUid(exhaustive: true);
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
        await widget.access.clearStoredCredential?.call(
          failedBindingEpoch: _binding.bindingEpoch,
        );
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
    if (folder.name.toUpperCase() != 'INBOX') {
      _pendingOpenTarget = null;
    }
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
    final folders = _displayFolders;
    final selected = await showUiSheet<MailFolder>(
      context,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final colors = theme.colorScheme;
        return UiSheetBody(
          title: '全部文件夹',
          subtitle: _binding.email,
          children: [
            for (final (index, folder) in folders.indexed)
              DecoratedBox(
                decoration: UbaaTheme.groupedRowDecoration(
                  colors,
                  first: index == 0,
                  last: index == folders.length - 1,
                ),
                child: Material(
                  color: folder.name == _currentFolder
                      ? colors.primaryContainer.withValues(alpha: 0.45)
                      : Colors.transparent,
                  borderRadius: UbaaTheme.groupedRowRadius(
                    first: index == 0,
                    last: index == folders.length - 1,
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    selected: folder.name == _currentFolder,
                    leading: Icon(
                      mailFolderIcon(folder.kind),
                      color: folder.name == _currentFolder
                          ? colors.primary
                          : colors.onSurfaceVariant,
                    ),
                    title: Text(
                      mailFolderTitle(folder),
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: folder.name == _currentFolder
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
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
                                fontWeight: FontWeight.w700,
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
                ),
              ),
          ],
        );
      },
    );
    if (selected != null && mounted) _selectFolder(selected);
  }

  Future<void> _openEnvelopeActions(MailEnvelope item) async {
    final isTrash = _currentKind == MailFolderKind.trash;
    final action = await showUiSheet<String>(
      context,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final colors = theme.colorScheme;
        return UiSheetBody(
          title: mailSubjectDisplay(item.subject),
          subtitle:
              '${mailSenderSummary(item.from)} · ${mailDateFull(item.dateUnixSecs)}',
          children: [
            ListTile(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
              ),
              leading: Icon(
                item.seen
                    ? Icons.mark_email_unread_outlined
                    : Icons.mark_email_read_outlined,
              ),
              title: Text(item.seen ? '标为未读' : '标为已读'),
              onTap: () => Navigator.pop(sheetContext, 'seen'),
            ),
            ListTile(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
              ),
              leading: Icon(
                item.flagged ? Icons.star_rounded : Icons.star_border_rounded,
                color: item.flagged ? UbaaTheme.warning(colors) : null,
              ),
              title: Text(item.flagged ? '取消星标' : '添加星标'),
              onTap: () => Navigator.pop(sheetContext, 'flag'),
            ),
            if (!isTrash)
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
                ),
                leading: Icon(Icons.delete_outline, color: colors.error),
                title: Text('移至回收站', style: TextStyle(color: colors.error)),
                onTap: () => Navigator.pop(sheetContext, 'trash'),
              ),
          ],
        );
      },
    );
    if (action == null || !mounted) return;
    if (action == 'seen') unawaited(_toggleSeen(item));
    if (action == 'flag') unawaited(_toggleFlagged(item));
    if (action == 'trash') unawaited(_moveToTrash(item));
  }

  void _applySearch(String value) {
    final trimmed = value.trim();
    if (trimmed == _keyword) return;
    if (trimmed.isNotEmpty) {
      _pendingOpenTarget = null;
    }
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
        settings: const RouteSettings(name: _mailComposeRouteName),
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
    if (!mounted) return;
    if (sent == true) {
      unawaited(_refreshLive());
    } else if (_pendingOpenTarget != null) {
      _tryOpenPendingUid();
    }
  }

  Future<void> _openDetail(MailEnvelope item) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        settings: const RouteSettings(name: _mailDetailRouteName),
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
    if (mounted && _pendingOpenTarget != null) {
      _tryOpenPendingUid();
    }
  }

  String _cacheTimestampLabel() {
    final at = _snapshotFetchedAt?.toLocal();
    if (at == null) return '离线缓存快照';
    return '离线快照 · ${at.month}月${at.day}日 ${uiClock(at)}';
  }

  Widget _buildAccountMenu(ThemeData theme, ColorScheme colors) =>
      PopupMenuButton<String>(
        key: const ValueKey('mail-account-menu'),
        tooltip: '邮箱设置',
        padding: EdgeInsets.zero,
        onSelected: (action) {
          if (action == 'aliases') unawaited(_openAliasDialog());
          if (action == 'rebind') widget.onRebind();
          if (action == 'unbind') unawaited(_confirmUnbind());
        },
        itemBuilder: (_) => [
          if (_binding.email case final email?) ...[
            PopupMenuItem<String>(
              enabled: false,
              height: 54,
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: colors.primaryContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.mail_outline_rounded,
                      size: 16,
                      color: colors.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          email,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          _binding.aliases.isEmpty
                              ? '北航校园邮箱'
                              : '已添加 ${_binding.aliases.length} 个发件别名',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const PopupMenuDivider(height: 1),
          ],
          PopupMenuItem<String>(
            value: 'aliases',
            child: Row(
              children: [
                Icon(
                  Icons.alternate_email_rounded,
                  size: 18,
                  color: colors.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                const Text('管理发件邮箱（学号 / 别名）'),
              ],
            ),
          ),
          PopupMenuItem<String>(
            value: 'rebind',
            child: Row(
              children: [
                Icon(
                  Icons.vpn_key_outlined,
                  size: 18,
                  color: colors.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                const Text('重新绑定专用密码'),
              ],
            ),
          ),
          PopupMenuItem<String>(
            value: 'unbind',
            child: Row(
              children: [
                Icon(Icons.link_off_rounded, size: 18, color: colors.error),
                const SizedBox(width: 10),
                Text('解绑校园邮箱', style: TextStyle(color: colors.error)),
              ],
            ),
          ),
        ],
        child: Container(
          width: UiSearchField.height,
          height: UiSearchField.height,
          decoration: BoxDecoration(
            color: colors.surfaceContainerHigh,
            shape: BoxShape.circle,
          ),
          child: Icon(Icons.more_vert_rounded, color: colors.onSurfaceVariant),
        ),
      );

  Widget _buildFolderBar(ThemeData theme, ColorScheme colors) {
    final folders = _displayFolders;
    return Row(
      children: [
        Expanded(
          child: UiChipStrip(
            spacing: 8,
            bleed: false,
            children: [
              for (final folder in folders)
                _buildFolderChip(theme, colors, folder),
            ],
          ),
        ),
        const SizedBox(width: 6),
        IconButton(
          key: const ValueKey('mail-folder-switcher'),
          tooltip: '全部文件夹',
          visualDensity: VisualDensity.compact,
          onPressed: _openFolderSheet,
          icon: Icon(
            Icons.folder_copy_outlined,
            size: 19,
            color: colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _buildFolderChip(
    ThemeData theme,
    ColorScheme colors,
    MailFolder folder,
  ) {
    final selected = folder.name == _currentFolder;
    return ChoiceChip(
      selected: selected,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      avatar: Icon(
        mailFolderIcon(folder.kind),
        size: 16,
        color: selected ? colors.onPrimaryContainer : colors.onSurfaceVariant,
      ),
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(mailFolderTitle(folder)),
          if (folder.unreadCount > 0) ...[
            const SizedBox(width: 5),
            Text(
              '${folder.unreadCount}',
              style: theme.textTheme.labelSmall?.copyWith(
                color: selected ? colors.primary : colors.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
      ),
      onSelected: (_) => _selectFolder(folder),
    );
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
    final gutter = UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width);
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return Stack(
      children: [
        Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, 8, gutter, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: UiSearchField(
                          controller: _search,
                          hintText: '搜索「$_activeFolderLabel」…',
                          onSubmitted: _applySearch,
                          onClear: () {
                            _search.clear();
                            _applySearch('');
                          },
                        ),
                      ),
                      if (!hasScope) ...[
                        const SizedBox(width: 8),
                        SizedBox.square(
                          dimension: UiSearchField.height,
                          child: Material(
                            color: colors.surfaceContainerHigh,
                            shape: const CircleBorder(),
                            clipBehavior: Clip.antiAlias,
                            child: IconButton(
                              key: const ValueKey('mail-refresh'),
                              tooltip: '刷新',
                              onPressed: _refreshing || widget.connecting
                                  ? null
                                  : () => _refreshLive(),
                              icon: _refreshing
                                  ? const LoadingGlyph(dimension: 18)
                                  : Icon(
                                      Icons.refresh_rounded,
                                      color: colors.onSurfaceVariant,
                                    ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(width: 8),
                      _buildAccountMenu(theme, colors),
                    ],
                  ),
                  const SizedBox(height: 10),
                  _buildFolderBar(theme, colors),
                  if (_isCachedSnapshot) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerHigh.withValues(
                          alpha: 0.7,
                        ),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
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
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (_bindingRevoked) ...[
                    const SizedBox(height: 10),
                    Container(
                      key: const ValueKey('mail-rebind-banner'),
                      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                      decoration: BoxDecoration(
                        color: colors.errorContainer,
                        borderRadius: BorderRadius.circular(
                          UbaaTheme.cardRadius,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.vpn_key_off_outlined,
                            size: 20,
                            color: colors.onErrorContainer,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '邮箱专用密码已失效，请重新绑定（不会影响学校账号登录）。',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onErrorContainer,
                                height: 1.4,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          TextButton(
                            style: TextButton.styleFrom(
                              foregroundColor: colors.onErrorContainer,
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: widget.onRebind,
                            child: const Text('重新绑定'),
                          ),
                        ],
                      ),
                    ),
                  ] else if (_error != null && _items.isNotEmpty) ...[
                    const SizedBox(height: 10),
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
                        padding: EdgeInsets.fromLTRB(
                          gutter,
                          24,
                          gutter,
                          96 + bottomInset,
                        ),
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
                          gutter,
                          4,
                          gutter,
                          96 + bottomInset,
                        ),
                        itemCount: _items.length + 1,
                        itemBuilder: (context, index) {
                          if (index == _items.length) {
                            return _buildFooter(theme, colors);
                          }
                          final item = _items[index];
                          return _MailEnvelopeRow(
                            item: item,
                            first: index == 0,
                            last: index == _items.length - 1,
                            onTap: () => _openDetail(item),
                            onToggleFlagged: () => _toggleFlagged(item),
                            onShowActions: () =>
                                unawaited(_openEnvelopeActions(item)),
                          );
                        },
                      ),
                    ),
            ),
          ],
        ),
        if (!_bindingRevoked)
          Positioned(
            right: ubaaCreateButtonMargin,
            bottom: ubaaCreateButtonMargin + bottomInset,
            child: ubaaCreateButton(
              key: const ValueKey('mail-compose-fab'),
              tooltip: '写信',
              onPressed: _openCompose,
            ),
          ),
      ],
    );
  }

  Widget _buildFooter(ThemeData theme, ColorScheme colors) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
    child: Column(
      children: [
        if (_nextBeforeUid != null) ...[
          OutlinedButton(
            key: const ValueKey('mail-load-more'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(148, 40),
              padding: const EdgeInsets.symmetric(horizontal: 20),
            ),
            onPressed: _loadingMore ? null : _loadMore,
            child: Text(_loadingMore ? '加载中…' : '加载更多邮件'),
          ),
          const SizedBox(height: 12),
        ],
        Text(
          mailImapLimitHint,
          textAlign: TextAlign.center,
          style: theme.textTheme.labelSmall?.copyWith(
            color: colors.onSurfaceVariant.withValues(alpha: 0.85),
            height: 1.45,
          ),
        ),
      ],
    ),
  );
}

class _MailEnvelopeRow extends StatelessWidget {
  const _MailEnvelopeRow({
    required this.item,
    required this.first,
    required this.last,
    required this.onTap,
    required this.onToggleFlagged,
    required this.onShowActions,
  });

  final MailEnvelope item;
  final bool first;
  final bool last;
  final VoidCallback onTap;
  final VoidCallback onToggleFlagged;
  final VoidCallback onShowActions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final unread = !item.seen;
    final radius = UbaaTheme.groupedRowRadius(first: first, last: last);

    return DecoratedBox(
      decoration: UbaaTheme.groupedRowDecoration(
        colors,
        first: first,
        last: last,
      ),
      child: Material(
        color: unread
            ? colors.primary.withValues(alpha: dark ? 0.065 : 0.032)
            : Colors.transparent,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          onLongPress: onShowActions,
          onSecondaryTap: onShowActions,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: MailSenderAvatar(
                    address: item.from.firstOrNull,
                    size: 38,
                    muted: item.seen,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (unread) ...[
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: colors.primary,
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Expanded(
                            child: Text(
                              mailSenderSummary(item.from),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: unread
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: unread
                                    ? colors.onSurface
                                    : colors.onSurface.withValues(alpha: 0.88),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (item.hasAttachments) ...[
                            Icon(
                              Icons.attach_file_rounded,
                              size: 14,
                              color: colors.onSurfaceVariant,
                            ),
                            const SizedBox(width: 4),
                          ],
                          Text(
                            mailDateShort(item.dateUnixSecs),
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                              fontWeight: unread
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: unread
                                  ? colors.primary
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              mailSubjectDisplay(item.subject),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontSize: 13.5,
                                height: 1.38,
                                fontWeight: unread
                                    ? FontWeight.w500
                                    : FontWeight.w400,
                                color: unread
                                    ? colors.onSurface
                                    : colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Tooltip(
                            message: item.flagged ? '取消星标' : '添加星标',
                            child: InkResponse(
                              radius: 18,
                              onTap: onToggleFlagged,
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: Icon(
                                  item.flagged
                                      ? Icons.star_rounded
                                      : Icons.star_border_rounded,
                                  size: 19,
                                  color: item.flagged
                                      ? UbaaTheme.warning(colors)
                                      : colors.outline.withValues(alpha: 0.55),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
