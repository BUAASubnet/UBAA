import 'package:ubaa_bindings/ubaa_bindings.dart'
    show FinanceIncome, FinancePrivateReimbursement;

import '../common/cache_management.dart';
import '../common/route.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show FinanceIncome, FinancePrivateReimbursement, FinanceReimbursementStatus;

typedef FinanceSnapshot = FinanceQuerySnapshot<FinanceIncome>;
typedef FinancePrivateReimbursementSnapshot =
    FinanceQuerySnapshot<FinancePrivateReimbursement>;

/// 财务查询记录及本次读取的离线保存结果。
final class FinanceQuerySnapshot<T> {
  FinanceQuerySnapshot({
    required List<T> entries,
    required this.total,
    required this.route,
    required this.fetchedAt,
    required this.fromCache,
    required this.savedForOffline,
    this.saveError,
  }) : entries = List.unmodifiable(entries);
  final List<T> entries;
  final int total;
  final ConnectionMode route;
  final DateTime fetchedAt;
  final bool fromCache, savedForOffline;
  final CacheMaintenanceFailure? saveError;
}

abstract interface class FinanceService {
  Future<FinanceSnapshot?> cached();
  Future<FinanceSnapshot> refresh();
  Future<FinancePrivateReimbursementSnapshot?> cachedPrivateReimbursements();
  Future<FinancePrivateReimbursementSnapshot> refreshPrivateReimbursements();
}
