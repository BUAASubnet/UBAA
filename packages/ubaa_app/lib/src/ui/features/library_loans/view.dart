import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../../store/resource_slot.dart';
import '../../app/navigation/shell_utility.dart' show UtilityLaunchRequest;
import '../../common/slot_visibility_scope.dart';
import 'package:ubaa_app/src/ui/common/state_panel.dart';
import '../../common/detail_fields.dart';
import '../../common/error_card.dart' show FriendlyErrorCard;
import 'package:ubaa_app/src/ui/common/tag.dart';
import 'package:ubaa_app/src/ui/shared/app_bar_slot.dart'
    show UiUtilitySyncScope, UiUtilitySyncState;
import 'package:ubaa_app/src/ui/shared/feedback.dart';
import 'package:ubaa_app/src/ui/shared/loading.dart';
import 'package:ubaa_app/src/ui/shared/refresh.dart';
import 'package:ubaa_app/src/ui/shared/sync_status.dart' show uiIsTouchPlatform;
import 'package:ubaa_app/src/ui/shared/text.dart' show uiNonBlank;
import 'package:ubaa_app/src/ui/shared/when.dart' show uiShortDateTime;
import 'package:ubaa_app/src/ui/theme.dart';
import 'package:ubaa_app/src/ui/write_callbacks.dart';

/// 当前借阅独立页面：读取当前账号的完整借阅范围，并提供单本续借。
///
/// 页面只消费 facade 投影；账号、路线与写入确认由外层保存和协调。
class LibraryLoansView extends StatefulWidget {
  const LibraryLoansView({
    required this.read,
    this.renew,
    this.slot,
    this.launchRequest,
    super.key,
  });

  final LibraryLoansReader read;
  final LibraryLoanRenewStarter? renew;
  final ResourceSlot<ReadResult<LibraryLoans>>? slot;
  final ValueListenable<UtilityLaunchRequest?>? launchRequest;

  @override
  State<LibraryLoansView> createState() => _LibraryLoansViewState();
}

class _LibraryLoansViewState extends State<LibraryLoansView> {
  static const _syncKey = 'library_loans';
  ReadResult<LibraryLoans>? _result;
  UiError? _error;
  bool _loading = false;
  int _loadRevision = 0;
  int _readerRevision = 0;
  int _handledLaunchId = 0;
  String? _renewing;
  bool _needsRenewalReadback = false;

  void _onSlotChanged() {
    if (!mounted) return;
    final slot = widget.slot;
    if (slot == null || slot.isDisposed) return;
    final next = slot.value.data;
    if (next != null && !identical(next, _result)) {
      setState(() => _result = next);
    } else {
      setState(() {});
    }
  }

  bool _slotHasFreshData() {
    final slot = widget.slot;
    return slot != null &&
        !slot.isDisposed &&
        slot.value.hasData &&
        !slot.isStale(clock.now());
  }

  @override
  void initState() {
    super.initState();
    widget.slot?.addListener(_onSlotChanged);
    _result = widget.slot?.value.data;
    final initialLaunch = widget.launchRequest?.value;
    final consumedInitial = initialLaunch != null && initialLaunch.consume();
    final forceFromLaunch = consumedInitial && initialLaunch.forceRefresh;
    if (consumedInitial) _handledLaunchId = initialLaunch.id;
    widget.launchRequest?.addListener(_onLaunchRequest);
    if (forceFromLaunch || !_slotHasFreshData()) {
      unawaited(_load(forceRefresh: forceFromLaunch));
    }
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
    if (request.forceRefresh) {
      unawaited(_load(forceRefresh: true));
    }
  }

  @override
  void didUpdateWidget(covariant LibraryLoansView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.launchRequest, widget.launchRequest)) {
      oldWidget.launchRequest?.removeListener(_onLaunchRequest);
      widget.launchRequest?.addListener(_onLaunchRequest);
      _onLaunchRequest();
    }
    final slotChanged = !identical(oldWidget.slot, widget.slot);
    if (slotChanged) {
      oldWidget.slot?.removeListener(_onSlotChanged);
      widget.slot?.addListener(_onSlotChanged);
    }
    if (oldWidget.read != widget.read) {
      _readerRevision++;
      _result = widget.slot?.value.data;
      _needsRenewalReadback = false;
      _error = null;
      _renewing = null;
      if (!_slotHasFreshData()) {
        unawaited(_load());
      } else {
        _loading = false;
      }
    } else if (slotChanged) {
      final cached = widget.slot?.value.data;
      if (cached != null) {
        _result = cached;
      }
    }
  }

  @override
  void deactivate() {
    UiUtilitySyncScope.publish(context, _syncKey, null);
    super.deactivate();
  }

  @override
  void dispose() {
    widget.launchRequest?.removeListener(_onLaunchRequest);
    widget.slot?.removeListener(_onSlotChanged);
    super.dispose();
  }

  Future<bool> _load({bool forceRefresh = false}) async {
    final revision = ++_loadRevision;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final fresh = forceRefresh || _needsRenewalReadback;
      final result = await widget.read(forceRefresh: fresh);
      if (!mounted || revision != _loadRevision) return false;
      setState(() {
        _result = result;
        if (fresh) _needsRenewalReadback = false;
        _error = null;
        _loading = false;
      });
      return true;
    } on Object catch (error) {
      if (!mounted || revision != _loadRevision) return false;
      setState(() {
        _error = error is UiError
            ? error
            : const UiError(
                code: UbaaErrorCode.upstreamUnavailable,
                title: '借阅记录读取失败',
                message: '读取失败，请稍后重试',
              );
        _loading = false;
      });
      return false;
    }
  }

  Future<bool> _refresh() => _load(forceRefresh: true);

  bool _canRenew(ReadResult<LibraryLoans> result, LibraryLoan loan) {
    if (widget.renew == null ||
        _renewing != null ||
        _needsRenewalReadback ||
        _error != null ||
        (loan.canRenewTimes ?? 0) <= 0) {
      return false;
    }
    if (result.partialError != null) return false;
    final ev = result.evidence;
    if (ev != null && (ev.origin == DataOrigin.persisted || !ev.complete)) {
      return false;
    }
    final slot = widget.slot;
    if (slot != null && !slot.isDisposed) {
      final state = slot.value;
      if (state.stale || state.issue != null) return false;
      if (!state.isBusy && !state.canExecuteWrites) return false;
    }
    return true;
  }

  Future<void> _renew(LibraryLoan loan) async {
    final renew = widget.renew;
    if (renew == null || _renewing != null || _needsRenewalReadback) return;
    final readerRevision = _readerRevision;
    setState(() => _renewing = loan.id);
    try {
      final result = await renew(libraryLoanRenewRequestFromLoan(loan));
      if (!mounted || readerRevision != _readerRevision || result == null) {
        return;
      }
      UbaaFeedback.showActionResult(context, result);
      if (result.success &&
          !await _readBackRenewal() &&
          mounted &&
          readerRevision == _readerRevision) {
        UbaaFeedback.markReadback(
          context,
          WriteOperation.libraryLoanRenew,
          _error,
          null,
        );
        UbaaFeedback.showWarning(context, '续借已成功，借阅记录暂未更新，请刷新查看', _error);
      }
    } on UiError catch (error) {
      if (!mounted || readerRevision != _readerRevision) return;
      UbaaFeedback.showWarning(context, error.message, error);
      if (error.code == UbaaErrorCode.outcomeUnknown &&
          !await _readBackRenewal() &&
          mounted &&
          readerRevision == _readerRevision) {
        UbaaFeedback.markReadback(
          context,
          WriteOperation.libraryLoanRenew,
          _error,
          error,
        );
      }
    } finally {
      if (mounted && readerRevision == _readerRevision) {
        setState(() => _renewing = null);
      }
    }
  }

  Future<bool> _readBackRenewal() async {
    setState(() => _needsRenewalReadback = true);
    return _refresh();
  }

  List<Widget> _headerItems(
    List<LibraryLoan>? loans,
    UiError? error, {
    required bool hasScope,
  }) => [
    if (_loading &&
        _renewing == null &&
        !uiIsTouchPlatform(context) &&
        !hasScope)
      const LoadingPlaceholder(compact: true),
    if (loans != null)
      _Header(
        total: loans.length,
        loading: _loading,
        showRefresh: !uiIsTouchPlatform(context) && !hasScope,
        onRefresh: _refresh,
      ),
    if (error != null)
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: FriendlyErrorCard(
          error: error,
          allowManualRetry: true,
          onRetry: _refresh,
        ),
      ),
    if (loans != null && loans.isEmpty)
      const SizedBox(
        height: 280,
        child: UiStatePanel(
          icon: Icons.menu_book_outlined,
          title: '暂无待还图书',
          detail: '当前账号没有未归还的借阅记录',
        ),
      ),
  ];

  @override
  Widget build(BuildContext context) {
    final hasScope = UiUtilitySyncScope.hasScope(context);
    if (hasScope) {
      UiUtilitySyncScope.publish(
        context,
        _syncKey,
        UiUtilitySyncState(
          onRefresh: _refresh,
          busy: _loading && _renewing == null,
          updatedAt: _result?.evidence?.fetchedAt,
        ),
      );
    }
    final result = _result;
    final Widget body;
    if (result == null) {
      body = PullToRefresh(
        onRefresh: _refresh,
        child: RefreshViewport(
          child: _error != null
              ? UiStatePanel(
                  icon: Icons.cloud_off_outlined,
                  // 权限类错误（如当前路线不支持）自带更准确的标题。
                  title: _error!.code == UbaaErrorCode.permissionDenied
                      ? _error!.title
                      : '借阅记录读取失败',
                  detail: _error!.message,
                  action: '重试',
                  actionIcon: Icons.refresh,
                  onAction: _refresh,
                  error: _error,
                )
              : const LoadingPlaceholder(),
        ),
      );
    } else {
      final loans = result.data.entries;
      final error = _error;
      final insets = UbaaTheme.pageInsets(context, top: 8);
      final hasLoans = loans.isNotEmpty;
      body = PullToRefresh(
        onRefresh: _refresh,
        child: CustomScrollView(
          key: const PageStorageKey<String>('library-loans-page'),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                insets.left,
                insets.top,
                insets.right,
                hasLoans ? 0 : insets.bottom,
              ),
              sliver: SliverList.list(
                children: _headerItems(loans, error, hasScope: hasScope),
              ),
            ),
            if (hasLoans) ...[
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: insets.left),
                sliver: SliverList.builder(
                  itemCount: loans.length,
                  itemBuilder: (context, index) {
                    final loan = loans[index];
                    return _LoanCard(
                      loan: loan,
                      renewing: _renewing == loan.id,
                      renewEnabled: _canRenew(result, loan),
                      onRenew: () => _renew(loan),
                    );
                  },
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  insets.left,
                  8,
                  insets.right,
                  insets.bottom,
                ),
                sliver: const SliverToBoxAdapter(child: _FooterNote()),
              ),
            ],
          ],
        ),
      );
    }
    final slot = widget.slot;
    return slot == null
        ? body
        : SlotVisibilityScope(slots: [slot], child: body);
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.total,
    required this.loading,
    required this.showRefresh,
    required this.onRefresh,
  });

  final int total;
  final bool loading;
  final bool showRefresh;
  final Future<bool> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '共 $total 本在借',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (showRefresh)
            IconButton(
              tooltip: '刷新',
              onPressed: loading ? null : onRefresh,
              icon: const Icon(Icons.refresh),
            ),
        ],
      ),
    );
  }
}

class _LoanCard extends StatelessWidget {
  const _LoanCard({
    required this.loan,
    required this.renewing,
    required this.renewEnabled,
    required this.onRenew,
  });

  final LibraryLoan loan;
  final bool renewing;
  final bool renewEnabled;
  final VoidCallback onRenew;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final author = loan.author;
    final location = loan.location;
    final (statusLabel, statusTone) = switch (loan.status) {
      LibraryLoanStatus.overdue => ('已超期', UiTagTone.error),
      LibraryLoanStatus.soon => ('即将到期', UiTagTone.warning),
      LibraryLoanStatus.normal || LibraryLoanStatus.other => (null, null),
    };
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    loan.title,
                    style: theme.textTheme.titleMedium,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (statusLabel != null) ...[
                  const SizedBox(width: 8),
                  UiTag(statusLabel, tone: statusTone!),
                ],
              ],
            ),
            if (author != null && uiNonBlank(author) != null) ...[
              const SizedBox(height: 4),
              Text(
                author,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
            const SizedBox(height: 10),
            DetailField(label: '借阅日期', value: _date(loan.loanDate)),
            DetailField(label: '应还日期', value: _date(loan.dueDate)),
            if (location != null && uiNonBlank(location) != null)
              DetailField(label: '馆藏地', value: location),
            const SizedBox(height: 10),
            // 待核对时续借不可用，主操作换成只读核对，避免同时出现两个入口。
            Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      UiTag('续借 ${_count(loan.renewTimes)} 次'),
                      UiTag(_renewable(loan.canRenewTimes)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: renewEnabled ? onRenew : null,
                  icon: renewing
                      ? const LoadingGlyph()
                      : const Icon(Icons.autorenew, size: 18),
                  label: Text(renewing ? '处理中' : '续借'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _date(String? raw) =>
      raw == null || raw.trim().isEmpty ? '—' : uiShortDateTime(raw);

  static String _count(int? value) => value == null ? '未知' : '$value';

  static String _renewable(int? value) => switch (value) {
    null => '可续借次数未知',
    0 => '不可续借',
    final count => '可续借 $count 次',
  };
}

class _FooterNote extends StatelessWidget {
  const _FooterNote();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
    child: Text(
      '续借结果与应还日期以学校图书馆记录为准。',
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}
