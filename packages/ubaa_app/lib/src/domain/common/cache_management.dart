import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeCacheUsage, CacheError;

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeCacheUsage, CacheError;

/// 兼容别名：供并行分支尚未清理的旧引用（如 finance）使用，Wave 7 统一移除。
typedef CacheMaintenanceFailure = CacheError;

extension BridgeCacheUsageX on BridgeCacheUsage {
  int get totalBytes => contentBytes + databaseBytes;

  String get formattedDatabaseBytes => formatCacheBytes(databaseBytes);
}

String formatCacheBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// 返回此结果即表示内容清除已提交；空间回收故障不能伪装为事务失败。
final class CacheClearOutcome {
  const CacheClearOutcome({
    this.usage,
    required this.compacted,
    this.maintenanceError,
    this.cacheReady = true,
  });
  final BridgeCacheUsage? usage;
  final bool compacted;
  final bool cacheReady;
  final CacheError? maintenanceError;
}
