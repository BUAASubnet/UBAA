import '../../contracts/app_service.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:meta/meta.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_app/src/contracts/lifecycle.dart';
import 'package:ubaa_app/src/contracts/offline.dart';
import '../state/models.dart' show controllerHomeDefaultFeatures;
import '../state/state.dart' show ControllerState;
import '../state/types.dart' show AppPhase, SessionRecoveryStatus;

mixin ControllerOfflineCache on ControllerState {
  @internal
  Future<void> internalRestoreCachedHome(LocalAccount account) async {
    internalOpenAgenda(account);
    final backend = internalBackend;
    if (backend is! OfflineCacheBackend) return;
    final offline = backend as OfflineCacheBackend;
    final accountEpoch = internalCacheLifecycle.invalidateOffline();
    final opened = Completer<void>();
    internalOfflineOpenFuture = opened.future;
    bool current() =>
        !internalDisposed &&
        !internalIsSigningOut &&
        !internalRebuildingBackend &&
        accountEpoch == internalOfflineAccountEpoch &&
        identical(backend, internalBackend) &&
        internalLocalAccount?.id == account.id &&
        (internalPhase == AppPhase.home ||
            internalPhase == AppPhase.loggingIn ||
            // 冷启动在进入首页前限时预读缓存。
            internalPhase == AppPhase.checkingSession);
    try {
      final key = await internalLocalAccountStore!.cacheKey(account);
      try {
        if (!current()) return;
        await offline.openOfflineAccount(account, key);
        opened.complete();
      } finally {
        key.fillRange(0, key.length, 0);
      }
      if (!current()) return;
      unawaited(internalLoadWriteReadbacks());
      final profileEpoch = internalLifecycleEpoch;
      final campus = accountScope.effectiveCampus;
      unawaited(internalRestoreCachedProfile(backend, account, profileEpoch));
      final read = await internalReadCurrentCachedHome(offline, current);
      if (read == null || !current()) return;
      final (projections, policy, readEpoch) = read;
      if (readEpoch != internalLifecycleEpoch ||
          policy != internalLoginForm.routePolicy)
        return;
      if (readEpoch != profileEpoch)
        unawaited(internalRestoreCachedProfile(backend, account, readEpoch));
      if (projections.any((projection) => projection.accountId == account.id) &&
          backend is ConfirmedAppServiceAccountBackend) {
        (backend as ConfirmedAppServiceAccountBackend)
            .confirmAppServiceAccount();
      }
      _restoreCachedProjections(projections, account, campus);
      internalLocalCacheError = projections.error == null
          ? null
          : internalRecordFailure(
              projections.error!,
              DiagnosticOperation.initialization,
            );
      internalNotify();
      await internalFlushHomeProjection();
    } on Object catch (error, stackTrace) {
      if (!current()) return;
      internalLocalCacheError = internalRecordFailure(
        error,
        DiagnosticOperation.initialization,
        stackTrace: stackTrace,
      );
      internalNotify();
    } finally {
      if (!opened.isCompleted) opened.complete();
    }
  }

  void _restoreCachedProjections(
    OfflineHomeRead projections,
    LocalAccount account,
    CampusArea campus,
  ) {
    for (final projection in projections) {
      final feature = projection.feature;
      if (!featureAudience(feature).matches(accountScope)) continue;
      if (feature == FeatureId.cgyy && campus != accountScope.effectiveCampus) {
        continue;
      }
      final view = projection.readContext.query?.view;
      final supplement =
          (feature == FeatureId.bykc &&
              view == FeatureQueryView.bykcChosenCourses) ||
          (feature == FeatureId.cgyy && view == FeatureQueryView.cgyyOrders);
      if (projection.accountId != account.id ||
          (feature == FeatureId.schedule && internalUsesWeeklyHomeSchedule) ||
          (!controllerHomeDefaultFeatures.contains(feature) && !supplement)) {
        continue;
      }
      final previous = internalHomeDefaults[feature]!;
      // 磁盘慢于网络时不能倒退；当前查询面板不接收首页默认查询的数据。
      if ((previous.evidence != null &&
              previous.evidence!.origin != DataOrigin.persisted) ||
          previous.status == FeatureLoadStatus.success ||
          previous.status == FeatureLoadStatus.empty)
        continue;
      final snapshot = projection.toSnapshot().copyWith(
        readContext: supplement ? projection.readContext : previous.readContext,
      );
      internalHomeDefaults[feature] = snapshot;
      if (supplement) continue;
      final visible = internalSnapshots[feature]!;
      if (visible.readContext?.query == null &&
          (visible.evidence == null ||
              visible.evidence!.origin == DataOrigin.persisted) &&
          visible.status != FeatureLoadStatus.success &&
          visible.status != FeatureLoadStatus.empty) {
        internalSnapshots[feature] = snapshot.copyWith(
          readContext: visible.readContext,
        );
      }
    }
  }

  @internal
  Future<(OfflineHomeRead, RoutePolicy, int)?> internalReadCurrentCachedHome(
    OfflineCacheBackend offline,
    bool Function() ownsAccount,
  ) async {
    // 账号库的打开不从属于某条路线；投影则每次固定路线和页面代次。
    while (ownsAccount()) {
      final epoch = internalLifecycleEpoch,
          policy = internalLoginForm.routePolicy;
      try {
        final result = offline is HomeCachedReadBackend
            ? await (offline as HomeCachedReadBackend)
                  .readCachedHomeForScheduleMode(
                    policy,
                    includeToday: !internalUsesWeeklyHomeSchedule,
                  )
            : await offline.readCachedHome(policy);
        if (!ownsAccount()) return null;
        if (epoch != internalLifecycleEpoch ||
            policy != internalLoginForm.routePolicy)
          continue;
        return (result, policy, epoch);
      } on Object {
        if (!ownsAccount()) return null;
        if (epoch != internalLifecycleEpoch ||
            policy != internalLoginForm.routePolicy)
          continue;
        rethrow;
      }
    }
    return null;
  }

  @internal
  Future<void> internalCloseOfflineAccount({bool remove = false}) async {
    internalCacheLifecycle.invalidateOffline();
    final backend = internalBackend;
    // 退出同步撤销日程访问，缓存关闭失败也要完成日程关闭。
    await Future.wait<void>([
      internalCloseAgenda(),
      () async {
        if (backend is! OfflineCacheBackend) return;
        final offline = backend as OfflineCacheBackend;
        await offline.deactivateOfflineAccount();
        final account = internalLocalAccount;
        if (remove && account != null) {
          await offline.clearOfflineAccount(accountId: account.id);
        }
      }(),
    ]);
    // 清理登录材料与缓存保留账号别名和原缓存密钥，避免失去日程身份。
  }

  @internal
  Future<void> internalRejectMismatchedAccount() async {
    if (internalBackend case final RawDiagnosticsLifecycle backend) {
      backend.endLocalSession();
    }
    internalClearCurrentSessionGrant();
    internalLocalDataGeneration++;
    internalSessionLifecycle.invalidate();
    internalCacheLifecycle.invalidateReads();
    internalUser = null;
    internalActiveRoutes = const [];
    internalResetFeatureSnapshots();
    internalSessionRecoveryStatus = SessionRecoveryStatus.needsLogin;
    internalSetPhase(AppPhase.login);
    final scope = internalCaptureSessionScope();
    final formRevision = internalLoginCredentialRevision;
    final accounts = internalLocalAccountStore;
    final snapshot = internalSharedAccountSnapshot;
    Future<void> revokeAccount() async {
      if (accounts is SecureLocalAccountStore &&
          scope.backend is SharedAccountReleaseBackend) {
        if (snapshot == null) return;
        try {
          final revoked = await accounts.revokeBinding(snapshot);
          if (scope.isCurrent) internalSharedAccountSnapshot = revoked.snapshot;
          await (scope.backend as SharedAccountReleaseBackend)
              .releaseSharedAccount(revoked);
        } on LocalAccountConflict {
          // 其他进程已取代原快照，不清理新账号的票据。
        }
      } else {
        await accounts?.signOut();
      }
    }

    try {
      // 同步入队两个关闭动作，不能在等待安全索引时让新登录先启用缓存。
      await Future.wait<void>([revokeAccount(), internalCloseOfflineAccount()]);
    } on Object catch (error, stackTrace) {
      if (!scope.isCurrent || formRevision != internalLoginCredentialRevision)
        return;
      internalError = internalRecordFailure(
        error,
        DiagnosticOperation.logout,
        stackTrace: stackTrace,
      );
      internalNotify();
    }
  }
}
