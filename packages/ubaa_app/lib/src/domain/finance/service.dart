import 'package:ubaa_bindings/ubaa_bindings.dart' show FinanceIncome;

import '../common/route.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart' show FinanceIncome;

/// 本次接口范围的完整记录及来源时间，不推断银行到账。
final class FinanceSnapshot {
  FinanceSnapshot({
    required List<FinanceIncome> entries,
    required this.total,
    required this.route,
    required this.fetchedAt,
    required this.fromCache,
    required this.savedForOffline,
    this.saveError,
  }) : entries = List.unmodifiable(entries);
  final List<FinanceIncome> entries;
  final int total;
  final ConnectionMode route;
  final DateTime fetchedAt;
  final bool fromCache, savedForOffline;
  final String? saveError;
}

abstract interface class FinanceService {
  Future<FinanceSnapshot?> cached();
  Future<FinanceSnapshot> refresh();
}
