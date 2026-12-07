import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../shared/sync_status.dart';
import '../../features/home/shell_helpers.dart';

typedef UiShellSyncState = ({
  bool pulling,
  bool userRefreshing,
  HomeState? home,
  ValueListenable<HomeState>? homeListenable,
  ValueListenable<SyncActivity>? homeActivity,
  FeatureId? featureId,
  bool canSaveSemester,
  ValueListenable<(FeatureSnapshot, String)?> visiblePage,
  Map<FeatureId, FeatureSnapshot> snapshots,
  Map<FeatureId, ValueListenable<FeatureSnapshot>> snapshotListenables,
  bool showHome,
  bool showCampus,
  CampusAccountOverview? campus,
  ValueListenable<CampusAccountOverview>? campusListenable,
});

SyncActivity _snapshotActivity(FeatureSnapshot? snapshot, bool pulling) {
  if (pulling || snapshot?.status != FeatureLoadStatus.loading) {
    return SyncActivity.idle;
  }
  if (snapshot?.readContext?.query?.fullRefresh == true) {
    return SyncActivity.userRefreshing;
  }
  if (snapshot?.refining ?? false) return SyncActivity.silentRevalidating;
  final hasData =
      (snapshot?.details.isNotEmpty ?? false) ||
      snapshot?.overview != null ||
      snapshot?.updatedAt != null ||
      snapshot?.evidence != null;
  // 首次无缓存加载时正文已展示线性加载条，标题栏不再重复转圈。
  return hasData ? SyncActivity.silentRevalidating : SyncActivity.idle;
}

SyncActivity _homeEffectiveActivity(
  HomeState? home,
  SyncActivity? rawActivity,
  bool pulling,
) {
  if (pulling || (home?.offline ?? false)) return SyncActivity.idle;
  if (rawActivity != null) {
    return rawActivity == SyncActivity.initialLoading
        ? SyncActivity.idle
        : rawActivity;
  }
  if (home == null || !home.busy) return SyncActivity.idle;
  return home.projected ? SyncActivity.silentRevalidating : SyncActivity.idle;
}

Widget shellSyncStatus(
  BuildContext context, {
  required UiShellSyncState state,
  required Future<void> Function()? refresh,
}) {
  final (
    :pulling,
    :userRefreshing,
    :home,
    :homeListenable,
    :homeActivity,
    :featureId,
    :canSaveSemester,
    :visiblePage,
    :snapshots,
    :snapshotListenables,
    :showHome,
    :showCampus,
    :campus,
    :campusListenable,
  ) = state;
  Widget status(
    Object key,
    SyncActivity activity,
    DateTime? updatedAt, {
    String? notice,
    VoidCallback? onShowDetails,
  }) => UiSyncStatus(
    key: ValueKey(key),
    activity: userRefreshing && !pulling
        ? SyncActivity.userRefreshing
        : activity,
    updatedAt: updatedAt,
    notice: notice,
    onShowDetails: onShowDetails,
    onRefresh: refresh,
    refreshTooltip:
        featureId == null ||
            (featureId == FeatureId.schedule && canSaveSemester)
        ? '刷新'
        : '刷新当前查询',
  );
  if (featureId case final feature?) {
    return _buildFeatureSyncStatus(
      feature: feature,
      visiblePage: visiblePage,
      snapshotListenables: snapshotListenables,
      snapshots: snapshots,
      pulling: pulling,
      status: status,
    );
  }
  if (showHome) {
    return _buildHomeSyncStatus(
      context: context,
      home: home,
      homeListenable: homeListenable,
      homeActivity: homeActivity,
      pulling: pulling,
      status: status,
    );
  }
  if (showCampus) {
    return _buildCampusSyncStatus(
      campus: campus,
      campusListenable: campusListenable,
      pulling: pulling,
      status: status,
    );
  }
  return status('other', SyncActivity.idle, null);
}

typedef _StatusBuilder =
    Widget Function(
      Object scope,
      SyncActivity activity,
      DateTime? updatedAt, {
      String? notice,
      VoidCallback? onShowDetails,
    });

Widget _buildFeatureSyncStatus({
  required FeatureId feature,
  required ValueListenable<(FeatureSnapshot, String)?> visiblePage,
  required Map<FeatureId, ValueListenable<FeatureSnapshot>> snapshotListenables,
  required Map<FeatureId, FeatureSnapshot> snapshots,
  required bool pulling,
  required _StatusBuilder status,
}) {
  Widget buildForSnapshot(
    FeatureSnapshot? pageSnap,
    FeatureSnapshot? fallback,
  ) {
    final snapshot = pageSnap?.feature == feature ? pageSnap : fallback;
    return status(
      ('feature', feature),
      _snapshotActivity(snapshot, pulling),
      snapshot?.updatedAt ?? snapshot?.evidence?.fetchedAt,
    );
  }

  final slotListenable = snapshotListenables[feature];
  return ValueListenableBuilder<(FeatureSnapshot, String)?>(
    valueListenable: visiblePage,
    builder: (context, page, _) {
      if (slotListenable != null) {
        return ValueListenableBuilder<FeatureSnapshot>(
          valueListenable: slotListenable,
          builder: (context, slotSnap, _) =>
              buildForSnapshot(page?.$1, slotSnap),
        );
      }
      return buildForSnapshot(page?.$1, snapshots[feature]);
    },
  );
}

Widget _buildHomeSyncStatus({
  required BuildContext context,
  required HomeState? home,
  required ValueListenable<HomeState>? homeListenable,
  required ValueListenable<SyncActivity>? homeActivity,
  required bool pulling,
  required _StatusBuilder status,
}) {
  Widget buildHomeStatus(HomeState? effectiveHome, SyncActivity? activity) =>
      status(
        'home',
        _homeEffectiveActivity(effectiveHome, activity, pulling),
        effectiveHome?.updatedAt,
        notice: homeSyncNotice(effectiveHome),
        onShowDetails: effectiveHome == null
            ? null
            : () => showHomeSyncDetails(context, effectiveHome),
      );

  if (homeListenable != null) {
    return ValueListenableBuilder<HomeState>(
      valueListenable: homeListenable,
      builder: (context, liveHome, _) {
        if (homeActivity != null) {
          return ValueListenableBuilder<SyncActivity>(
            valueListenable: homeActivity,
            builder: (context, act, _) => buildHomeStatus(liveHome, act),
          );
        }
        return buildHomeStatus(liveHome, null);
      },
    );
  }
  if (homeActivity != null) {
    return ValueListenableBuilder<SyncActivity>(
      valueListenable: homeActivity,
      builder: (context, act, _) => buildHomeStatus(home, act),
    );
  }
  return buildHomeStatus(home, null);
}

Widget _buildCampusSyncStatus({
  required CampusAccountOverview? campus,
  required ValueListenable<CampusAccountOverview>? campusListenable,
  required bool pulling,
  required _StatusBuilder status,
}) {
  Widget buildCampusStatus(CampusAccountOverview? o) {
    final metrics = o?.metrics.data;
    final loading =
        o != null &&
        (o.identity.loading || o.metrics.loading || o.network.loading);
    final hasData =
        o?.identity.data != null || metrics != null || o?.network.data != null;
    final activity = (!loading || pulling)
        ? SyncActivity.idle
        : (hasData
              ? SyncActivity.silentRevalidating
              : SyncActivity.initialLoading);
    return status(
      'me',
      activity,
      uiOldestUpdate([
        o?.identity.data?.fetchedAt,
        o?.network.data?.fetchedAt,
        for (final metric in [
          metrics?.cardBalance,
          metrics?.networkBalance,
          metrics?.unreadMail,
          metrics?.borrowedBooks,
          metrics?.cloudStorageRemaining,
        ])
          if (metric is CampusMetricValue) metric?.fetchedAt,
      ]),
    );
  }

  if (campusListenable != null) {
    return ValueListenableBuilder<CampusAccountOverview>(
      valueListenable: campusListenable,
      builder: (context, liveCampus, _) => buildCampusStatus(liveCampus),
    );
  }
  return buildCampusStatus(campus);
}
