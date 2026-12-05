import 'package:meta/meta.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart' show DiagnosticOperation;

import '../../contracts/backend.dart';
import '../state/state.dart';
import '../state/types.dart' show AppPhase;

mixin ControllerAccountScope on ControllerState {
  int _ownerGeneration = 0;
  int _readRevision = 0;
  Future<void>? _preferenceWrite;

  @override
  @internal
  void internalResetAccountScope() {
    _ownerGeneration++;
    _preferenceWrite = null;
    internalAccountScope = AccountScope.initial;
  }

  bool Function() _captureOwner() {
    final session = internalCaptureSessionScope();
    final generation = _ownerGeneration;
    final username = internalUser?.username;
    return () =>
        session.isCurrent &&
        generation == _ownerGeneration &&
        username != null &&
        username == internalUser?.username;
  }

  Future<void> syncAccountScope() async {
    final backend = internalBackend;
    if (backend is! AccountScopeBackend) return;
    final current = _captureOwner();
    if (!current()) return;
    final revision = ++_readRevision;
    final write = _preferenceWrite;
    if (write != null) {
      await write.onError((_, _) {});
      if (!current() || revision != _readRevision) return;
    }
    try {
      final value = await (backend as AccountScopeBackend).accountScope();
      if (current() && revision == _readRevision) _publishScope(value);
    } on Object {
      if (current() && revision == _readRevision) rethrow;
    }
  }

  @override
  @internal
  Future<void> internalSyncAccountScope() async {
    try {
      await syncAccountScope();
    } on Object catch (error, stackTrace) {
      internalRecordFailure(
        error,
        DiagnosticOperation.initialization,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> setCampusPreference(CampusPreference preference) {
    final current = _captureOwner();
    if (internalPhase != AppPhase.home || !current()) {
      return Future.error(
        const BackendException(UbaaErrorCode.operationConflict),
      );
    }
    _readRevision++;
    final backend = internalBackend;
    final previous =
        _preferenceWrite?.onError((_, _) {}) ?? Future<void>.value();
    late final Future<void> request;
    request = previous
        .then((_) async {
          if (!current()) {
            throw const BackendException(UbaaErrorCode.operationConflict);
          }
          final next = backend is AccountScopeBackend
              ? await (backend as AccountScopeBackend).setCampusPreference(
                  preference,
                )
              : internalAccountScope.copyWith(campusPreference: preference);
          if (current()) _publishScope(next);
        })
        .whenComplete(() {
          if (identical(_preferenceWrite, request)) _preferenceWrite = null;
        });
    return _preferenceWrite = request;
  }

  void _publishScope(AccountScope value) {
    final previous = internalAccountScope;
    if (value == previous) return;
    internalAccountScope = value;
    final affected = <FeatureId>{
      if (previous.effectiveCampus != value.effectiveCampus) ...[
        FeatureId.cgyy,
        FeatureId.hangzhouCgyy,
      ],
      for (final feature in FeatureId.values)
        if (featureAudience(feature).matches(previous) &&
            !featureAudience(feature).matches(value))
          feature,
    };
    if (affected.isNotEmpty) {
      for (final feature in affected) {
        final snapshot = FeatureSnapshot(feature: feature);
        internalSnapshots[feature] = snapshot;
        internalHomeDefaults[feature] = snapshot;
        internalFeatureRefreshGenerations.update(
          feature,
          (generation) => generation + 1,
          ifAbsent: () => 1,
        );
      }
      internalCacheLifecycle.invalidateReads();
      for (final scope in internalReadScopes.toList()) {
        if (affected.contains(scope.feature)) scope.cancel();
      }
    }
    internalNotify();
  }
}
