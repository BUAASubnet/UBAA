import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:meta/meta.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_app/src/contracts/offline.dart';
import '../state/state.dart' show ControllerState;
import '../state/types.dart' show AppPhase;

mixin ControllerLocalReadOptions on ControllerState {
  @internal
  Future<FeatureResult> internalLocalFirstOptions(
    FeatureQuery query,
    bool forceRefresh,
    Future<FeatureResult> Function() read, {
    FeatureId feature = FeatureId.schedule,
  }) async {
    if (internalClearingBusinessCache) {
      return internalAcademicTermsConflict();
    }
    if (forceRefresh ||
        internalBackend is! OfflineQueryBackend ||
        internalLocalAccount == null) {
      return read();
    }
    final backend = internalBackend;
    final account = internalLocalAccount!;
    final lifecycle = internalLifecycleEpoch, epoch = internalReadCacheEpoch;
    final policy = internalLoginForm.routePolicy;
    bool current() =>
        !internalDisposed &&
        !internalIsSigningOut &&
        internalPhase == AppPhase.home &&
        identical(backend, internalBackend) &&
        lifecycle == internalLifecycleEpoch &&
        epoch == internalReadCacheEpoch &&
        internalLocalAccount?.id == account.id &&
        policy == internalLoginForm.routePolicy;
    Future<FeatureResult?> localRead() async {
      try {
        await internalOfflineOpenFuture;
        if (!current()) return null;
        final cached = await (backend as OfflineQueryBackend).readCachedQuery(
          feature,
          query,
          policy,
        );
        if (!current()) return null;
        if (cached.error != null) {
          internalLocalCacheError = internalRecordFailure(
            cached.error!,
            DiagnosticOperation.read,
            feature: feature,
          );
        }
        final value = cached.projection;
        if (value == null ||
            value.accountId != account.id ||
            value.feature != feature ||
            !value.readContext.hasSameQuery(query) ||
            (policy == RoutePolicy.direct &&
                value.route != ConnectionMode.direct) ||
            (policy == RoutePolicy.webvpn &&
                value.route != ConnectionMode.webvpn)) {
          return null;
        }
        final snapshot = value.toSnapshot();
        return snapshot.details.isEmpty
            ? FeatureResult.empty(
                resolvedRoute: snapshot.resolvedRoute,
                evidence: snapshot.evidence,
              )
            : FeatureResult.success(
                details: snapshot.details,
                resolvedRoute: snapshot.resolvedRoute,
                evidence: snapshot.evidence,
              );
      } on Object catch (error, stackTrace) {
        if (current()) {
          internalLocalCacheError = internalRecordFailure(
            error,
            DiagnosticOperation.read,
            feature: feature,
            stackTrace: stackTrace,
          );
        }
        return null;
      }
    }

    // 先检查本地缓存，避免缓存命中时重复读盘或立刻启动无谓的在线请求。
    final local = await localRead();
    if (local != null) {
      final completeWeeksHit =
          feature == FeatureId.schedule &&
          query.view == FeatureQueryView.scheduleWeeks &&
          local.evidence?.complete == true;
      if (!completeWeeksHit) {
        // 在线任务继续更新原内存与持久范围；只读选项不需要等它完成。
        unawaited(read().then((_) {}, onError: (_) {}));
      }
      return local;
    }
    return read();
  }
}
