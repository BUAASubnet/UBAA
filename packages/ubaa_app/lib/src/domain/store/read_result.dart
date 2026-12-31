import 'package:meta/meta.dart';

import '../common/error.dart';
import '../common/route.dart';
import '../feature/data_evidence.dart';
import 'slot_state.dart';

/// 页码从 1 开始。服务端明确提供的续页标记优先于页数推算。
@immutable
final class PageInfo {
  const PageInfo({
    required this.page,
    required this.size,
    required this.total,
    this.totalPages,
    this.hasMore,
  });

  final int page;
  final int size;
  final int total;
  final int? totalPages;
  final bool? hasMore;

  int get effectiveTotalPages {
    if (totalPages case final pages? when pages > 0) return pages;
    if (total <= 0) return 1;
    final pageSize = size > 0 ? size : 1;
    return (total + pageSize - 1) ~/ pageSize;
  }

  bool get canLoadNext => hasMore ?? page < effectiveTotalPages;
}

/// 仓库无需知道业务数据的类型即可读取元数据、标记部分失败。
abstract interface class ReadMetadata {
  ConnectionMode? get resolvedRoute;
  DataEvidence? get evidence;
  PageInfo? get pagination;
  UiError? get partialError;
  bool get switchedFallback;
  bool get authRecovered;

  ReadMetadata withPartialError(UiError? error);
}

/// 成绩监听按引用识别每次读取，避免依赖 FRB 列表字段的相等性。
@immutable
final class ReadResult<T> implements ReadMetadata {
  const ReadResult({
    required this.data,
    this.resolvedRoute,
    this.evidence,
    this.pagination,
    this.partialError,
    this.switchedFallback = false,
    this.authRecovered = false,
  });

  final T data;
  @override
  final ConnectionMode? resolvedRoute;
  @override
  final DataEvidence? evidence;
  @override
  final PageInfo? pagination;
  @override
  final UiError? partialError;
  @override
  final bool switchedFallback;
  @override
  final bool authRecovered;

  @override
  ReadResult<T> withPartialError(UiError? error) => ReadResult<T>(
    data: data,
    resolvedRoute: resolvedRoute,
    evidence: evidence,
    pagination: pagination,
    partialError: error,
    switchedFallback: switchedFallback,
    authRecovered: authRecovered,
  );
}

extension WriteableSlotState<T> on SlotState<ReadResult<T>> {
  bool get canExecuteWrites {
    final result = data;
    if (result == null ||
        stale ||
        isBusy ||
        issue != null ||
        result.partialError != null) {
      return false;
    }
    final evidence = result.evidence;
    return evidence == null ||
        (evidence.origin != DataOrigin.persisted && evidence.complete);
  }
}
