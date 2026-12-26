part of 'mapping.dart';

CacheUsageSummary bridgeCacheUsageSummary(
  BridgeCacheUsage value,
  String accountId,
) => CacheUsageSummary(
  accountId: accountId,
  entryCount: value.entryCount.toInt(),
  contentBytes: value.contentBytes.toInt(),
  databaseBytes: value.databaseBytes.toInt(),
  reusableBytes: value.reusableBytes.toInt(),
  softLimitBytes: value.softLimitBytes.toInt(),
  hardLimitBytes: value.hardLimitBytes.toInt(),
);

CacheMaintenanceFailure? bridgeCacheMaintenanceFailure(CacheError? error) =>
    switch (error) {
      null => null,
      CacheError.unavailable => CacheMaintenanceFailure.unavailable,
      CacheError.invalidInput => CacheMaintenanceFailure.invalidInput,
      CacheError.corrupt => CacheMaintenanceFailure.corrupt,
      CacheError.unsupportedVersion =>
        CacheMaintenanceFailure.unsupportedVersion,
      CacheError.inactive => CacheMaintenanceFailure.inactive,
      CacheError.superseded => CacheMaintenanceFailure.superseded,
      CacheError.capacity => CacheMaintenanceFailure.capacity,
      CacheError.busy => CacheMaintenanceFailure.busy,
    };
