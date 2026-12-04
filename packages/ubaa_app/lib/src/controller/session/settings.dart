import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:meta/meta.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_app/src/contracts/backend.dart';
import 'package:ubaa_app/src/contracts/routing.dart';
import '../state/activity.dart';
import '../state/models.dart' show RecoveryRequest;
import '../state/state.dart' show ControllerState;
import '../state/types.dart' show AppPhase;

mixin ControllerSettings on ControllerState {
  Object? _queuedRouteSelection;

  bool get hasQueuedRouteSelection => _queuedRouteSelection != null;

  @internal
  Future<void> internalSetRoutePolicyController(RoutePolicy value) async {
    if (internalDisposed || isLoggingIn || internalIsSigningOut) return;
    // 显式重建的登录提交按路线代次作废，路线选择不能等待工厂。
    if (internalActiveRecovery case final recovery?
        when internalBackendRebuildCompletion == null &&
            (internalRebuildingBackend || recovery.rebuiltBackend != null)) {
      if (value == internalLoginForm.routePolicy) {
        _queuedRouteSelection = null;
        return;
      }
      await _setRouteAfterRecovery(value, recovery);
      return;
    }
    _queuedRouteSelection = null;
    await _applyRoutePolicy(value);
  }

  Future<void> _applyRoutePolicy(RoutePolicy value) async {
    final previousPolicy = internalLoginForm.routePolicy;
    if (previousPolicy == value && !internalRoutePolicyInFlight) return;
    final backend = internalBackend;
    final queries = {
      for (final entry in internalSnapshots.entries)
        if (entry.value.readContext?.query case final query?) entry.key: query,
    };
    final credentials = internalLoginCredentialRevision;
    final request = ++internalRoutePolicyGeneration;
    internalRoutePolicyReadRevision = internalReadRequestRevision;
    internalRoutePolicyInFlight = true;
    final activity = internalBeginOperationTransition(
      ControllerActivityKind.routeChange,
    );
    final epoch = internalLifecycleEpoch;
    bool isCurrent() =>
        !internalDisposed &&
        !internalIsSigningOut &&
        identical(backend, internalBackend) &&
        epoch == internalLifecycleEpoch &&
        credentials == internalLoginCredentialRevision &&
        request == internalRoutePolicyGeneration;
    try {
      if (isCurrent()) internalClearError();
      if (!isCurrent()) return;
      internalCancelLoginVerification(releasePassword: false, notify: false);
      BackendRouteSettings? settings;
      if (backend case final RoutePolicyBackend routeBackend) {
        if (backend case final NetworkChangeBackend networkBackend)
          networkBackend.cancelNetworkReads();
        settings = await routeBackend.setDefaultRoutePolicy(value);
        if (!isCurrent()) return;
      } else {
        await backend.prepareLogin(value);
        if (!isCurrent()) return;
        if (backend case final RouteSettingsBackend routeBackend) {
          settings = await routeBackend.routeSettings();
          if (!isCurrent()) return;
        }
      }
      if (settings case final routeSettings?) {
        internalApplyRouteSettings(routeSettings);
      } else {
        internalLoginForm = internalLoginForm.copyWith(routePolicy: value);
      }
      if (internalPhase == AppPhase.home &&
          backend is! RoutePolicyBackend &&
          settings != null &&
          !internalRoutePolicyHasSession(value, settings.activeRoutes)) {
        // 切换到尚未认证的固定路线时，不能继续展示旧用户数据；保留用户名和
        // 用户主动保存的凭据，回到登录页完成目标路线认证。
        internalUser = null;
        internalResetFeatureSnapshots();
        internalSetPhase(AppPhase.login);
      }
    } on BackendException catch (exception, stackTrace) {
      if (!isCurrent()) return;
      internalLoginForm = internalLoginForm.copyWith(
        routePolicy: previousPolicy,
      );
      internalError = internalRecordFailure(
        exception,
        DiagnosticOperation.routeChange,
        stackTrace: stackTrace,
      );
    } catch (error, stackTrace) {
      if (!isCurrent()) return;
      internalLoginForm = internalLoginForm.copyWith(
        routePolicy: previousPolicy,
      );
      internalError = internalRecordFailure(
        error,
        DiagnosticOperation.routeChange,
        stackTrace: stackTrace,
      );
    } finally {
      if (request == internalRoutePolicyGeneration)
        internalRoutePolicyInFlight = false;
      internalEndOperationTransition(activity);
      // 旧请求也可能是最后一个 transition；收尾必须通知首页恢复纯投影。
      internalNotify();
    }
    await _refreshAfterRouteSelection(backend, queries, isCurrent);
  }

  Future<void> _refreshAfterRouteSelection(
    UbaaBackend backend,
    Map<FeatureId, FeatureQuery> queries,
    bool Function() isCurrent,
  ) async {
    if (isCurrent() &&
        internalError == null &&
        backend is RoutePolicyBackend &&
        internalPhase == AppPhase.home) {
      internalHandleNetworkChange(online: internalNetworkOnline);
      await internalNetworkReady?.future;
      if (!isCurrent() || internalNetworkFailure != null) return;
      for (final entry in queries.entries) {
        if (internalSnapshots[entry.key]!.readContext?.hasSameQuery(
              entry.value,
            ) ??
            false) {
          unawaited(
            internalAutomaticSchoolAction(
              () => internalRefreshFeatureQuery(entry.key, entry.value),
            ),
          );
        }
      }
    }
    if (!isCurrent()) return;
    if (internalPhase == AppPhase.home) await internalSyncAccountScope();
    if (!isCurrent()) return;
    unawaited(
      internalAutomaticSchoolAction(
        () => internalQueueProfileRefresh(force: true),
      ),
    );
  }

  Future<void> _setRouteAfterRecovery(
    RoutePolicy value,
    RecoveryRequest recovery,
  ) async {
    final selection = _queuedRouteSelection = Object();
    final routeGeneration = internalRoutePolicyGeneration;
    final localDataGeneration = internalLocalDataGeneration;
    final account = internalLocalAccount?.id;
    final username = internalUser?.username;
    await recovery.completion.future;
    if (!identical(_queuedRouteSelection, selection)) return;
    _queuedRouteSelection = null;
    if (!recovery.recoveredSessionPublished ||
        internalDisposed ||
        internalIsSigningOut ||
        internalRebuildingBackend ||
        !identical(recovery.rebuiltBackend, internalBackend) ||
        recovery.epoch != internalLifecycleEpoch ||
        routeGeneration != internalRoutePolicyGeneration ||
        localDataGeneration != internalLocalDataGeneration ||
        account != internalLocalAccount?.id ||
        (account == null && username != internalUser?.username)) {
      return;
    }
    await internalSetRoutePolicyController(value);
  }
}
