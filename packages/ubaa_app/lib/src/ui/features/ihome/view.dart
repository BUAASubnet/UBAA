import 'dart:async';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/chip_strip.dart';
import '../../common/search_field.dart';
import '../../common/slot_visibility_scope.dart';
import '../../common/state_panel.dart';
import '../../shared/app_bar_slot.dart'
    show UiUtilitySyncScope, UiUtilitySyncState;
import '../../shared/create_button.dart';
import '../../shared/dialogs/confirmation.dart' show uiConfirmIrreversible;
import '../../shared/dialogs/form_page.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/feedback.dart';
import '../../shared/infinite_scroll.dart';
import '../../shared/loading.dart';
import '../../shared/refresh.dart';
import '../../shared/sync_status.dart' show uiIsTouchPlatform;
import '../../theme.dart';
part 'agreement.dart';
part 'create_appeal.dart';
part 'detail.dart';
part 'evaluate_appeal.dart';
part 'filters.dart';
part 'actions.dart';

UiError _ihomeError(Object error, String fallback) => error is UiError
    ? error
    : UiError(
        code: UbaaErrorCode.internalError,
        title: fallback,
        message: fallback,
      );

bool _ihomeUnknown(Object error, UiError issue) =>
    error is! UiError ||
    issue.action == UiErrorAction.verify ||
    issue.code == UbaaErrorCode.networkError ||
    issue.code == UbaaErrorCode.timeout;

/// 校园服务独立页面，按用户选择读取，不参与首页后台刷新。
class IhomeView extends StatefulWidget {
  const IhomeView({
    required this.service,
    this.store,
    this.scopeKey,
    this.connecting = false,
    super.key,
  });
  final IhomeService? service;
  final ResourceStore? store;
  final Object? scopeKey;
  final bool connecting;
  @override
  State<IhomeView> createState() => _IhomeViewState();
}

class _IhomeViewState extends State<IhomeView> {
  static const _syncKey = 'ihome';
  final _search = TextEditingController();
  IhomeScope _scope = IhomeScope.public;
  IhomeFilter _filter = IhomeFilter.all;
  int? _category;
  bool _notices = false, _loading = false, _hasMore = false;
  int _revision = 0, _configRevision = 0, _page = ihomeFirstPage;
  String _keyword = '';
  List<IhomeEntry> _entries = [];
  List<IhomeNotice> _announcements = [];
  IhomeConfig? _config;
  ConnectionMode? _configRoute;
  ResourceSlot<ReadResult<IhomeConfig>>? _configSlot;
  UiError? _error, _configError, _agreementError;
  String? _moreError;
  bool _loadingMore = false, _agreeing = false, _openingModal = false;
  ConnectionMode? _route;
  int _epoch = 0;
  final _modalScope = ValueNotifier<int>(0);
  final _details = <int, ReadResult<IhomeAppeal>>{};
  final _expanded = <String>{};
  final _detailLoading = <int>{};
  final _detailErrors = <int, UiError>{};
  final _busy = <int>{};
  final _submitting = <int>{};
  final _uncertain = <int>{};
  void _update(VoidCallback action) => setState(action);

  bool get _canCreateAppeal =>
      _config != null &&
      _config!.categories.isNotEmpty &&
      _config!.distributionDepartment != null &&
      _configRoute != null;

  DateTime Function() _nowReader() =>
      widget.store?.currentTimestamp ?? DateTime.now;

  void _onConfigSlotChanged() {
    if (!mounted) return;
    final slot = _configSlot;
    if (slot == null || slot.isDisposed) return;
    final entry = slot.value.data;
    if (entry != null &&
        (!identical(entry.data, _config) ||
            entry.resolvedRoute != _configRoute)) {
      setState(() {
        _config = entry.data;
        _configRoute = entry.resolvedRoute;
        _configError = null;
      });
    }
  }

  void _attachConfigSlot(ResourceSlot<ReadResult<IhomeConfig>>? next) {
    if (!identical(_configSlot, next)) {
      _configSlot?.removeListener(_onConfigSlotChanged);
      _configSlot = next;
      _configSlot?.addListener(_onConfigSlotChanged);
    }
  }

  void _syncConfigSlot() {
    final next = widget.store?.dynamicSlot<ReadResult<IhomeConfig>>(
      const IhomeConfigKey(),
    );
    _attachConfigSlot(next);
    final cached = _configSlot?.value.data;
    if (cached != null) {
      _config = cached.data;
      _configRoute = cached.resolvedRoute;
    }
  }

  bool _configIsFresh() {
    final slot = _configSlot;
    return slot != null &&
        !slot.isDisposed &&
        slot.value.hasData &&
        !slot.isStale(_nowReader()());
  }

  @override
  void initState() {
    super.initState();
    _syncConfigSlot();
    if (!widget.connecting) {
      unawaited(_load());
      if (!_configIsFresh()) unawaited(_loadConfig());
    }
  }

  @override
  void didUpdateWidget(covariant IhomeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service) ||
        !identical(oldWidget.store, widget.store) ||
        oldWidget.scopeKey != widget.scopeKey ||
        (oldWidget.connecting && !widget.connecting)) {
      final sameAccount =
          widget.scopeKey != null && oldWidget.scopeKey == widget.scopeKey;
      final scopeReset =
          !sameAccount ||
          !identical(oldWidget.service, widget.service) ||
          !identical(oldWidget.store, widget.store);
      _revision++;
      _configRevision++;
      _epoch++;
      if (scopeReset) _modalScope.value++;
      _pendingRead = null;
      _loading = _loadingMore = _agreeing = false;
      _moreError = null;
      _agreementError = null;
      if (!sameAccount) {
        _details.clear();
        _expanded.clear();
      }
      _detailLoading.clear();
      _detailErrors.clear();
      _busy.clear();
      _submitting.clear();
      _uncertain.clear();
      if (!sameAccount) {
        _entries = [];
        _announcements = [];
        _config = null;
        _configRoute = null;
        _hasMore = false;
        _page = ihomeFirstPage;
      }
      _syncConfigSlot();
      if (!widget.connecting) {
        unawaited(_load());
        if (!_configIsFresh()) unawaited(_loadConfig());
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
    _revision++;
    _configRevision++;
    _modalScope.value++;
    _modalScope.dispose();
    _configSlot?.removeListener(_onConfigSlotChanged);
    _search.dispose();
    super.dispose();
  }

  void _selectScope(IhomeScope scope) {
    setState(() {
      _scope = scope;
      _notices = false;
      _filter = scope == IhomeScope.mine ? IhomeFilter.newest : IhomeFilter.all;
      _keyword = '';
      _search.clear();
      _category = null;
    });
    unawaited(_load(reset: true));
  }

  void _setFilter(IhomeFilter value) => setState(() => _filter = value);
  void _setCategory(int? value) =>
      setState(() => _category = value == 0 ? null : value);
  String _entryKey(IhomeEntry e) => e.evaluation == null
      ? 'appeal:${e.appeal.id}'
      : 'evaluation:${e.evaluation!.id}';
  Future<void> _loadConfig({bool forceRefresh = false}) async {
    final service = widget.service;
    if (service == null || widget.connecting) return;
    final revision = ++_configRevision;
    final slot = _configSlot;
    try {
      final IhomeConfig config;
      final ConnectionMode? configRoute;
      final store = widget.store;
      if (store != null && store.activeBridgeClient != null) {
        await store.refreshDynamicSlot<ReadResult<IhomeConfig>>(
          const IhomeConfigKey(),
          userInitiated: forceRefresh,
          forceRefresh: forceRefresh,
          supersedeInFlight: true,
        );
        if (!mounted ||
            revision != _configRevision ||
            !identical(service, widget.service)) {
          return;
        }
        final activeSlot = _configSlot;
        if (activeSlot?.value.issue case final issue?) {
          setState(() => _configError = issue);
          return;
        }
        final entry = activeSlot?.value.data;
        if (entry == null) return;
        config = entry.data;
        configRoute = entry.resolvedRoute;
      } else if (slot != null && !slot.isDisposed) {
        final now = store?.currentTimestamp ?? DateTime.now;
        await slot.load(
          fetcher: (_) => service.config(),
          userInitiated: forceRefresh,
          now: now,
          forceRefresh: forceRefresh,
          supersedeInFlight: true,
        );
        if (!mounted ||
            revision != _configRevision ||
            !identical(service, widget.service)) {
          return;
        }
        if (slot.value.issue case final issue?) {
          setState(() => _configError = issue);
          return;
        }
        final entry = slot.value.data;
        if (entry == null) return;
        config = entry.data;
        configRoute = entry.resolvedRoute;
      } else {
        final result = await service.config();
        if (!mounted ||
            revision != _configRevision ||
            !identical(service, widget.service)) {
          return;
        }
        config = result.data;
        configRoute = result.resolvedRoute;
      }
      setState(() {
        _config = config;
        _configRoute = configRoute;
        _configError = null;
      });
    } on Object catch (error) {
      if (mounted &&
          revision == _configRevision &&
          identical(service, widget.service)) {
        setState(() => _configError = _ihomeError(error, '分类与设置读取失败'));
      }
    }
  }

  Future<void> _openCreateAppeal() async {
    final service = widget.service;
    final config = _config;
    final route = _configRoute;
    if (service == null ||
        config == null ||
        route == null ||
        !_canCreateAppeal ||
        widget.connecting ||
        _openingModal) {
      return;
    }
    setState(() => _openingModal = true);
    final generation = _modalScope.value;
    final IhomeCreateOutcome? outcome;
    try {
      outcome = await showUiPage<IhomeCreateOutcome>(
        context,
        builder: (_) => UiScopeBoundary(
          generation: _modalScope,
          child: IhomeCreateAppealPage(
            service: service,
            config: config,
            expectedRoute: route,
            generation: _modalScope,
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _openingModal = false);
      } else {
        _openingModal = false;
      }
    }
    if (!mounted || outcome == null || generation != _modalScope.value) return;
    setState(() {
      _scope = IhomeScope.mine;
      _notices = false;
      _filter = IhomeFilter.newest;
      _keyword = '';
      _search.clear();
      _category = null;
    });
    if (outcome == IhomeCreateOutcome.created) {
      UbaaFeedback.show(context, '诉求已提交，请等待审核', kind: UbaaFeedbackKind.success);
    } else {
      UbaaFeedback.showWarning(context, '已刷新，请核对最新诉求，避免重复提交', null);
    }
    await _load(reset: true);
  }

  Future<void> _openEvaluateAppeal(IhomeAppeal appeal) async {
    final service = widget.service;
    if (service == null || widget.connecting || _openingModal) return;
    setState(() => _openingModal = true);
    final generation = _modalScope.value;
    final IhomeEvaluateOutcome? outcome;
    try {
      outcome = await showUiPage<IhomeEvaluateOutcome>(
        context,
        builder: (_) => UiScopeBoundary(
          generation: _modalScope,
          child: IhomeEvaluateAppealPage(
            service: service,
            appeal: appeal,
            generation: _modalScope,
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _openingModal = false);
      } else {
        _openingModal = false;
      }
    }
    if (!mounted || outcome == null || generation != _modalScope.value) return;
    _details.remove(appeal.id);
    _detailErrors.remove(appeal.id);
    if (outcome == IhomeEvaluateOutcome.submitted) {
      UbaaFeedback.show(context, '评价已提交', kind: UbaaFeedbackKind.success);
    } else {
      UbaaFeedback.showWarning(context, '已刷新，请核对评价状态', null);
    }
    await _load(reset: true);
  }

  Future<void>? _pendingRead;
  Future<void> _refresh() {
    if (_config == null ||
        _configError != null ||
        (_configRoute != null && _route != null && _configRoute != _route)) {
      unawaited(_loadConfig(forceRefresh: true));
    }
    return _load();
  }

  Future<void> _load({bool more = false, bool reset = false}) {
    if (!reset && _pendingRead != null) return _pendingRead!;
    late final Future<void> read;
    read = _fetch(more: more, reset: reset).whenComplete(() {
      if (identical(_pendingRead, read)) _pendingRead = null;
    });
    _pendingRead = read;
    return read;
  }

  Future<void> _fetch({bool more = false, bool reset = false}) async {
    final service = widget.service;
    if (service == null) return;
    if (widget.connecting) {
      if (reset)
        setState(() {
          _entries = [];
          _announcements = [];
          _page = ihomeFirstPage;
          _hasMore = false;
          _expanded.clear();
          _details.clear();
        });
      return;
    }
    if (_busy.isNotEmpty) return;
    // 续页追加到同一列表，保留正在读取的详情。
    final revision = more ? _revision : ++_revision;
    final requested = more ? _page + 1 : ihomeFirstPage;
    setState(() {
      _loading = true;
      _loadingMore = more;
      _error = null;
      _moreError = null;
      if (!more) _detailLoading.clear();
      if (reset) {
        _entries = [];
        _announcements = [];
        _hasMore = false;
        _route = null;
        _expanded.clear();
        _details.clear();
      }
    });
    try {
      if (_notices) {
        final result = await service.notices();
        if (!mounted || revision != _revision) return;
        setState(() {
          _announcements = result.data;
          _route = result.resolvedRoute;
        });
      } else {
        IhomeQuery query(int page) => IhomeQuery(
          scope: _scope,
          page: page,
          limit: ihomeDefaultLimit,
          keyword: _keyword,
          filter: _filter,
          categoryId: _category,
        );
        final lastVisiblePage = more || reset ? requested : _page;
        var result = await service.page(query(requested));
        if (!mounted || revision != _revision) return;
        final received = [...result.data.entries];
        // 刷新已经展开的分页范围：首屏确认总页数后并行拉取剩余页，整批到达后替换。
        final targetLastPage = lastVisiblePage < result.data.lastPage
            ? lastVisiblePage
            : result.data.lastPage;
        if (!more && result.data.page < targetLastPage) {
          final pagesToFetch = [
            for (var p = result.data.page + 1; p <= targetLastPage; p++) p,
          ];
          final extraResults = await Future.wait(
            pagesToFetch.map((p) => service.page(query(p))),
          );
          if (!mounted || revision != _revision) return;
          for (var i = 0; i < pagesToFetch.length; i++) {
            final expectedPage = pagesToFetch[i];
            final next = extraResults[i];
            if (next.data.page != expectedPage) throw StateError('分页读取未前进');
            received.addAll(next.data.entries);
            result = next;
          }
        }
        final oldIds = more ? _entries.map(_entryKey).toSet() : <String>{};
        final unique = <IhomeEntry>[];
        for (final entry in received) {
          if (oldIds.add(_entryKey(entry))) unique.add(entry);
        }
        final stagnant =
            more && (result.data.page < requested || unique.isEmpty);
        setState(() {
          if (!stagnant) {
            if (!more) {
              final ids = unique.map((entry) => entry.appeal.id).toSet();
              _details.removeWhere((id, _) => !ids.contains(id));
            }
            _entries = more ? [..._entries, ...unique] : unique;
            _page = result.data.page;
          }
          _hasMore =
              !stagnant &&
              unique.isNotEmpty &&
              result.data.page < result.data.lastPage;
          _route = result.resolvedRoute;
        });
        if (_configRoute != null && _route != null && _configRoute != _route) {
          unawaited(_loadConfig(forceRefresh: true));
        }
        if (!more) {
          for (final entry in _entries) {
            if (_expanded.contains(_entryKey(entry))) {
              unawaited(_readDetail(entry.appeal.id));
            }
          }
        }
      }
    } on Object catch (error) {
      if (mounted && revision == _revision) {
        final issue = _ihomeError(error, '读取失败，请稍后重试');
        setState(() {
          if (more) {
            _moreError = issue.message;
          } else {
            _error = issue;
          }
        });
      }
    } finally {
      if (mounted && revision == _revision)
        setState(() => _loading = _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasScope = UiUtilitySyncScope.hasScope(context);
    if (widget.service == null) {
      if (hasScope) UiUtilitySyncScope.publish(context, _syncKey, null);
      return const UiStatePanel(
        icon: Icons.block_outlined,
        title: '此版本暂不支持 iHome',
      );
    }
    if (hasScope) {
      UiUtilitySyncScope.publish(
        context,
        _syncKey,
        UiUtilitySyncState(
          onRefresh: _refresh,
          busy:
              _loading ||
              _loadingMore ||
              _agreeing ||
              widget.connecting ||
              _busy.isNotEmpty,
        ),
      );
    }
    final showInlineRefresh = !uiIsTouchPlatform(context) && !hasScope;
    final empty = _notices ? _announcements.isEmpty : _entries.isEmpty;
    final needsAgreement =
        empty &&
        (_isIhomeAgreementError(_error) ||
            (!_notices && _isIhomeAgreementError(_configError)));
    if (needsAgreement) {
      final gate = _buildAgreementGate(context);
      final configSlot = _configSlot;
      return configSlot == null
          ? gate
          : SlotVisibilityScope(slots: [configSlot], child: gate);
    }
    final showConfigError =
        !_notices &&
        _configError != null &&
        (_error == null || _error!.message != _configError!.message);
    final headers = <Widget>[
      Row(
        children: [
          Expanded(
            child: UiChipStrip(
              spacing: 8,
              bleed: true,
              children: [
                for (final item in const [
                  (IhomeScope.public, '诉求广场'),
                  (IhomeScope.mine, '我的诉求'),
                  (IhomeScope.followed, '我的关注'),
                  (IhomeScope.appraised, '我的评价'),
                ])
                  ChoiceChip(
                    label: Text(item.$2),
                    selected: !_notices && _scope == item.$1,
                    onSelected: _busy.isNotEmpty
                        ? null
                        : (_) => _selectScope(item.$1),
                  ),
                ChoiceChip(
                  label: const Text('公告'),
                  selected: _notices,
                  onSelected: _busy.isNotEmpty
                      ? null
                      : (_) {
                          setState(() => _notices = true);
                          unawaited(_load(reset: true));
                        },
                ),
              ],
            ),
          ),
          if (showInlineRefresh)
            IconButton(
              tooltip: '刷新',
              onPressed: _loading || _busy.isNotEmpty ? null : _refresh,
              icon: const Icon(Icons.refresh),
            ),
        ],
      ),
      if (!_notices) ..._filters() else const SizedBox(height: 12),
      if (_loading && !_loadingMore && (empty || showInlineRefresh))
        const LoadingPlaceholder(compact: true),
      if (_error case final error?)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: UiInlineRetry(
            message: error.message,
            error: error,
            onRetry: () => _refresh(),
          ),
        ),
      if (showConfigError)
        UiInlineRetry(
          message: _configError!.message,
          error: _configError,
          onRetry: () => _loadConfig(forceRefresh: true),
        ),
      if (!_loading && _error == null && empty)
        const UiStatePanel(
          compact: true,
          icon: Icons.inbox_outlined,
          title: '暂无内容',
        ),
    ];
    final count = _notices ? _announcements.length : _entries.length;
    final indices = <Key, int>{
      for (var i = 0; i < count; i++)
        ValueKey(
          _notices ? '$_epoch:${_announcements[i].id}' : _entryKey(_entries[i]),
        ): headers.length + i,
    };
    final list = PullToRefresh(
      onRefresh: _refresh,
      child: ListView.builder(
        padding: UbaaTheme.pageInsets(
          context,
          top: 8,
          bottom: _canCreateAppeal ? 96 : 24,
        ),
        itemCount: headers.length + count + (_loadingMore ? 1 : 0),
        findChildIndexCallback: (key) => indices[key],
        itemBuilder: (context, index) {
          if (index < headers.length) return headers[index];
          final item = index - headers.length;
          if (item == count) return const LoadingPlaceholder(compact: true);
          if (_notices) {
            final notice = _announcements[item];
            return _IhomeNoticeCard(
              key: ValueKey('$_epoch:${notice.id}'),
              service: widget.service!,
              notice: notice,
            );
          }
          return _appealCard(context, _entries[item]);
        },
      ),
    );
    final content = _canCreateAppeal
        ? Stack(
            children: [
              Positioned.fill(child: list),
              ubaaPositionedCreateButton(
                key: const ValueKey('ihome-create'),
                tooltip: _config!.appealTitle,
                onPressed: widget.connecting || _openingModal
                    ? null
                    : _openCreateAppeal,
              ),
            ],
          )
        : list;
    final body = InfiniteScroll(
      loading: _loading,
      hasMore: _hasMore && _error == null && !_notices,
      error: _moreError,
      onLoadMore: widget.connecting || _busy.isNotEmpty
          ? null
          : () => _load(more: true),
      child: content,
    );
    final configSlot = _configSlot;
    return configSlot == null
        ? body
        : SlotVisibilityScope(slots: [configSlot], child: body);
  }
}
