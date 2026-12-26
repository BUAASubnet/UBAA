import 'package:meta/meta.dart';
import 'package:ubaa_app/domain.dart';

import '../../store/resource_keys.dart';
import '../../store/resource_store.dart';

/// 供 [InfiniteScroll] 消费的不可变分页展示状态。
@immutable
final class PagingState {
  const PagingState({
    this.generation = 0,
    this.loading = false,
    this.hasMore = false,
    this.error,
  });

  final int generation;
  final bool loading;
  final bool hasMore;
  final String? error;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PagingState &&
          other.generation == generation &&
          other.loading == loading &&
          other.hasMore == hasMore &&
          other.error == error;

  @override
  int get hashCode => Object.hash(generation, loading, hasMore, error);
}

/// 轻量泛型分页合并器：支持多页按键去重、账号切换重置与失效恢复重放。
class PagedList<T> {
  PagedList({required this.keyOf, this.firstPage = 1});

  final Object Function(T item) keyOf;
  final int firstPage;

  final List<T> _items = <T>[];
  PageInfo? _pageInfo;
  String? _accountId;
  bool _canContinue = false;
  int? _expectedLogicalPage;
  int _generation = 0;
  String? _error;

  int? _recoveryTargetPage;
  int? _recoveryNextPage;
  List<T>? _recoveryItems;
  PageInfo? _recoveryPageInfo;
  String? _recoveryAccountId;

  List<T> get items => List<T>.unmodifiable(_items);
  PageInfo? get pageInfo => _pageInfo;
  int get lastLoadedPage => _pageInfo?.page ?? 0;
  int get generation => _generation;
  bool get isLoading => _expectedLogicalPage != null;
  bool get isRecovering => _recoveryTargetPage != null;
  String? get error => _error;

  bool get canLoadNext =>
      !isRecovering && _canContinue && (_pageInfo?.canLoadNext ?? false);

  /// 恢复重放时下一次应请求的外部页码；不在恢复中或恢复失败等待重试时为 null。
  int? get nextRecoveryRequestPage =>
      _recoveryNextPage == null ? null : requestPageFor(_recoveryNextPage!);

  PagingState get pagingState => PagingState(
    generation: _generation,
    loading: isLoading,
    hasMore: canLoadNext,
    error: _error,
  );

  int requestPageFor(int logicalPage) => firstPage + logicalPage - 1;

  /// 开始请求下一页（或在恢复重放阶段请求下一个恢复页），返回外部页码。
  int? beginNextPage() {
    if (isLoading) return null;
    if (_recoveryTargetPage != null) {
      if (_error != null) {
        _error = null;
        _recoveryNextPage = 1;
        _recoveryItems = <T>[];
        _recoveryPageInfo = null;
        _recoveryAccountId = null;
      }
      final next = _recoveryNextPage;
      if (next == null) return null;
      _expectedLogicalPage = next;
      return requestPageFor(next);
    }
    if (!canLoadNext || _pageInfo == null) return null;
    _error = null;
    _expectedLogicalPage = _pageInfo!.page + 1;
    return requestPageFor(_expectedLogicalPage!);
  }

  /// 缓存或写入失效后保留当前已展示列表，并准备从首页重放至 [lastLoadedPage]。
  void beginRecovery() {
    _generation++;
    _expectedLogicalPage = null;
    _error = null;
    _canContinue = false;
    if (_items.isEmpty) {
      _clearRecovery();
      return;
    }
    _recoveryTargetPage = lastLoadedPage > 1 ? lastLoadedPage : 1;
    _recoveryNextPage = 1;
    _recoveryItems = <T>[];
    _recoveryPageInfo = null;
    _recoveryAccountId = null;
  }

  void fail([String message = '加载更多失败，请重试']) {
    _expectedLogicalPage = null;
    _error = message;
    if (_recoveryTargetPage != null) {
      _recoveryNextPage = null;
      _recoveryItems = null;
      _recoveryPageInfo = null;
      _recoveryAccountId = null;
    }
  }

  /// 放弃进行中的续载但不报错；恢复阶段被中断则按失败处理，保留原列表。
  void abandon() {
    if (_recoveryTargetPage != null) {
      fail();
      return;
    }
    _expectedLogicalPage = null;
  }

  void reset() {
    _generation++;
    _items.clear();
    _pageInfo = null;
    _accountId = null;
    _canContinue = false;
    _expectedLogicalPage = null;
    _error = null;
    _clearRecovery();
  }

  /// 页面始终订阅首页。首页重读后按原范围重放，过期的续页请求不能再合并。
  void prepareFirstPage() {
    if (lastLoadedPage > 1) {
      beginRecovery();
    } else if (isLoading || isRecovering) {
      reset();
    }
  }

  /// 续页只取本次读取完成后的结果，不订阅槽位中途发布的旧值。
  Future<void> loadNext<R>({
    required ResourceStore store,
    required DynamicResourceKey Function(int) keyFor,
    required void Function(ReadResult<R> result) accept,
  }) async {
    final generation = _generation;
    do {
      final page = beginNextPage();
      if (page == null) return;
      final key = keyFor(page);
      final slot = store.dynamicSlot<ReadResult<R>>(key);
      await store.refreshDynamicSlot<ReadResult<R>>(key, forceRefresh: true);
      if (_generation != generation || slot.isDisposed) return;
      final state = slot.value;
      if (!state.canExecuteWrites) {
        fail();
        return;
      }
      accept(state.data!);
    } while (nextRecoveryRequestPage != null);
  }

  void acceptResult<R>(
    ReadResult<R> result,
    Iterable<T> Function(R data) itemsOf,
  ) => acceptPage(
    itemsOf(result.data),
    pagination: result.pagination,
    evidence: result.evidence,
    partialError: result.partialError,
  );

  void acceptPage(
    Iterable<T> pageItems, {
    PageInfo? pagination,
    DataEvidence? evidence,
    UiError? partialError,
  }) {
    final incomingAccount = evidence?.accountId;
    final accountMismatch =
        _accountId != null &&
        incomingAccount != null &&
        incomingAccount != _accountId;

    if (_recoveryTargetPage != null) {
      if (accountMismatch) {
        reset();
        _error = '列表已更新，请刷新';
        return;
      }
      _acceptRecoveryPage(
        pageItems,
        pagination: pagination,
        evidence: evidence,
        partialError: partialError,
      );
      return;
    }

    if (accountMismatch) {
      final wasPending = _expectedLogicalPage != null;
      reset();
      if (wasPending) {
        _error = '列表已更新，请刷新';
        return;
      }
      if (pagination != null && pagination.page > 1) return;
    }

    final incomingPage = pagination?.page;
    final isFirstPageReset =
        _expectedLogicalPage == null &&
        (incomingPage == null || incomingPage <= 1);
    if (isFirstPageReset) {
      _replaceWithFirstPage(
        pageItems,
        pagination: pagination,
        evidence: evidence,
        partialError: partialError,
      );
      return;
    }

    if (!_isContinuable(evidence: evidence, partialError: partialError)) {
      fail();
      return;
    }

    final expected = _expectedLogicalPage ?? (lastLoadedPage + 1);
    if (pagination == null) {
      // 空续页缺少分页信息时，视为已到末尾。
      if (pageItems.isEmpty && _pageInfo != null) {
        _expectedLogicalPage = null;
        _canContinue = false;
        _pageInfo = PageInfo(
          page: _pageInfo!.page,
          size: _pageInfo!.size,
          total: _pageInfo!.total,
          totalPages: _pageInfo!.totalPages,
          hasMore: false,
        );
        return;
      }
      fail('列表已更新，请刷新');
      return;
    }
    if (pagination.page != expected) {
      fail('列表已更新，请刷新');
      return;
    }

    final added = _mergeInto(_items, pageItems);
    _expectedLogicalPage = null;
    _pageInfo = pagination;
    _accountId ??= incomingAccount;
    _canContinue = true;
    _error = added == 0 && pagination.canLoadNext ? '本页没有新增内容，请刷新列表' : null;
  }

  void _replaceWithFirstPage(
    Iterable<T> pageItems, {
    required PageInfo? pagination,
    required DataEvidence? evidence,
    required UiError? partialError,
  }) {
    _expectedLogicalPage = null;
    _error = null;
    _items.clear();
    _mergeInto(_items, pageItems);
    _pageInfo = pagination;
    _accountId = evidence?.accountId;
    _canContinue =
        pagination != null &&
        _isContinuable(evidence: evidence, partialError: partialError);
  }

  void _acceptRecoveryPage(
    Iterable<T> pageItems, {
    required PageInfo? pagination,
    required DataEvidence? evidence,
    required UiError? partialError,
  }) {
    if (!_isContinuable(evidence: evidence, partialError: partialError)) {
      fail('刷新失败，已保留原列表');
      return;
    }
    final expected = _recoveryNextPage ?? 1;
    final incomingPage = pagination?.page ?? expected;
    if (incomingPage != expected) {
      fail('列表已变化，请刷新');
      return;
    }
    final incomingAccount = evidence?.accountId;
    if (_recoveryAccountId != null &&
        incomingAccount != null &&
        incomingAccount != _recoveryAccountId) {
      fail('列表已变化，请刷新');
      return;
    }
    final buffer = _recoveryItems ??= <T>[];
    _mergeInto(buffer, pageItems);
    _expectedLogicalPage = null;
    _recoveryPageInfo = pagination ?? _recoveryPageInfo;
    _recoveryAccountId ??= incomingAccount;

    if (incomingPage < _recoveryTargetPage! &&
        (pagination?.canLoadNext ?? false)) {
      _recoveryNextPage = incomingPage + 1;
      return;
    }
    _items
      ..clear()
      ..addAll(buffer);
    _pageInfo = _recoveryPageInfo;
    _accountId = _recoveryAccountId ?? _accountId;
    _canContinue = pagination != null;
    _error = null;
    _clearRecovery();
  }

  void _clearRecovery() {
    _recoveryTargetPage = null;
    _recoveryNextPage = null;
    _recoveryItems = null;
    _recoveryPageInfo = null;
    _recoveryAccountId = null;
  }

  bool _isContinuable({
    required DataEvidence? evidence,
    required UiError? partialError,
  }) =>
      partialError == null &&
      evidence?.complete != false &&
      evidence?.origin != DataOrigin.persisted;

  int _mergeInto(List<T> target, Iterable<T> incoming) {
    final before = target.length;
    final indexed = <Object, int>{
      for (var i = 0; i < target.length; i++) keyOf(target[i]): i,
    };
    for (final item in incoming) {
      final key = keyOf(item);
      final existingIndex = indexed[key];
      if (existingIndex != null) {
        target[existingIndex] = item;
      } else {
        indexed[key] = target.length;
        target.add(item);
      }
    }
    return target.length - before;
  }
}
