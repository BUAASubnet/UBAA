import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../shared/sync_status.dart';
import '../../features/home/shell_helpers.dart';

typedef UiShellSyncState = ({
  bool pulling,
  bool userRefreshing,
  HomeState? home,
  ValueListenable<HomeState>? homeListenable,
  ValueListenable<SyncActivity>? homeActivity,
  bool showHome,
  bool showCampus,
  CampusAccountOverview? campus,
  ValueListenable<CampusAccountOverview>? campusListenable,
});

bool _homeShowsBodyLoader(HomeState? home) {
  if (home == null) return false;
  if (home.todos.isEmpty && !home.projected) return true;
  final judge = home.judgeSummaries;
  if (!home.offline &&
      judge != null &&
      judge.activity == SyncActivity.silentRevalidating &&
      judge.hasData) {
    return true;
  }
  final slot = home.schedule.slot;
  return (slot.data?.data.classes.isEmpty ?? true) &&
      slot.isBusy &&
      slot.data?.evidence == null &&
      slot.updatedAt == null;
}

SyncActivity _homeEffectiveActivity(
  HomeState? home,
  SyncActivity? rawActivity,
  bool pulling,
) {
  if (pulling || (home?.offline ?? false) || _homeShowsBodyLoader(home)) {
    return SyncActivity.idle;
  }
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
  Future<void> Function(FeatureId)? retrySource,
  required Future<void> Function()? refresh,
}) {
  final (
    :pulling,
    :userRefreshing,
    :home,
    :homeListenable,
    :homeActivity,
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
    bool allowUserRefreshing = true,
  }) => UiSyncStatus(
    key: ValueKey(key),
    activity: allowUserRefreshing && userRefreshing && !pulling
        ? SyncActivity.userRefreshing
        : activity,
    updatedAt: updatedAt,
    notice: notice,
    onShowDetails: onShowDetails,
    onRefresh: refresh,
    refreshTooltip: '刷新',
  );
  if (showHome) {
    return _buildHomeSyncStatus(
      context: context,
      home: home,
      homeListenable: homeListenable,
      homeActivity: homeActivity,
      retrySource: retrySource,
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
      bool allowUserRefreshing,
    });

Widget _buildHomeSyncStatus({
  required BuildContext context,
  required HomeState? home,
  required Future<void> Function(FeatureId)? retrySource,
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
            : () => showHomeSyncDetails(
                context,
                effectiveHome,
                retrySource: retrySource,
              ),
        allowUserRefreshing: !_homeShowsBodyLoader(effectiveHome),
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
    final initialLoading =
        o != null &&
        ((o.identity.loading && o.identity.data == null) ||
            (o.metrics.loading && o.metrics.data == null) ||
            (o.network.loading && o.network.data == null));
    final activity = (!loading || pulling)
        ? SyncActivity.idle
        : (initialLoading
              ? SyncActivity.initialLoading
              : SyncActivity.silentRevalidating);
    return status(
      'me',
      activity,
      uiOldestUpdate([
        o?.identity.data?.fetchedAtTime,
        o?.network.data?.fetchedAtTime,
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
