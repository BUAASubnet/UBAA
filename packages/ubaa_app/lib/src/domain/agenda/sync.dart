import 'models.dart';

enum AgendaSyncAction { pull, push, createConfirmed }

enum AgendaSyncPhase {
  idle,
  recovering,
  connecting,
  locating,
  creatingDirectory,
  downloading,
  uploading,
  verifying,
}

enum AgendaSyncStatus {
  upToDate,
  pending,
  needsCreation,
  locationUnknown,
  unverified,
  failed,
  conflict,
  outcomeUnknown,
}

final class AgendaSyncReport {
  const AgendaSyncReport({
    required this.status,
    required this.pendingCount,
    required this.changedCount,
    this.lastSyncedAt,
    this.strayCount = 0,
  });
  final AgendaSyncStatus status;
  final int pendingCount;
  final int changedCount;
  final int? lastSyncedAt;
  final int strayCount;
}

final class AgendaSyncState {
  const AgendaSyncState({
    this.report,
    this.running = false,
    this.phase,
    this.error,
    this.localPendingCount,
    this.lastSyncedAt,
    this.strayCount = 0,
  });
  final AgendaSyncReport? report;
  final bool running;
  final AgendaSyncPhase? phase;
  final Object? error;
  final int? localPendingCount;
  final int? lastSyncedAt;
  final int strayCount;
}

typedef AgendaSyncJob = Future<AgendaSyncReport> Function();
typedef AgendaSyncPrepare =
    AgendaSyncJob Function(AgendaSyncAction action, AgendaTime now);

/// 通过共用 Core 服务同步，不从日程领域层构造云盘请求。
abstract interface class AgendaSyncBackend {
  Future<bool> syncEnabled();

  /// 同步捕获创建确认的作用域；返回的作业在确认后才开始。
  AgendaSyncJob prepareSync(AgendaSyncAction action, AgendaTime now);
}

/// 可选能力：同步作业执行期间向宿主报告当前阶段。
abstract interface class AgendaSyncProgressBackend {
  AgendaSyncJob prepareSyncWithProgress(
    AgendaSyncAction action,
    AgendaTime now, {
    void Function(AgendaSyncPhase phase)? onPhase,
  });
}

/// 可选能力：停用同步、查询上次成功时间、重发及丢弃已清除的待核对记录。
abstract interface class AgendaSyncControlBackend {
  Future<void> disableSync();

  Future<int?> lastSyncedAt();

  AgendaSyncJob prepareForceRepublish(
    AgendaTime now, {
    void Function(AgendaSyncPhase phase)? onPhase,
  });

  AgendaSyncJob prepareDiscardClearedPending(
    AgendaTime now, {
    void Function(AgendaSyncPhase phase)? onPhase,
  });
}
