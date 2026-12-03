part of '../../app_controller.dart';

extension AppControllerSigninScan on AppController {
  bool get canScanSignin => internalBackend is SigninScanBackend;

  /// 扫码和确认都在本机完成。确认后由写入协调器独占一次提交。
  Future<bool> scanSignin({
    required String actionTarget,
    required Future<String?> Function() scan,
    required Future<bool> Function() confirmMismatch,
  }) async {
    if (internalSigninScanInFlight) return false;
    final scope = internalCaptureSessionScope();
    final route = internalRoutePolicyGeneration;
    int? preparedNetwork;
    var ownsScan = true;
    bool current() =>
        ownsScan &&
        scope.isCurrent &&
        !internalClearingBusinessCache &&
        internalPhase == AppPhase.home &&
        route == internalRoutePolicyGeneration &&
        (preparedNetwork == null || preparedNetwork == internalNetworkRevision);
    if (!current()) return false;
    final backend = scope.backend;
    if (backend is! SigninScanBackend) {
      throw _signinScanError(UbaaErrorCode.unsupported);
    }
    final target = actionTarget.trim();
    if (target.isEmpty) throw _signinScanError(UbaaErrorCode.invalidInput);
    final writer = backend as SigninScanBackend;
    internalSigninScanInFlight = true;
    internalNetworkHomeReadsPaused?.complete();
    internalNetworkHomeReadsPaused = null;
    SigninScanPreparation? preparation;
    void finishScan() {
      try {
        preparation?.cancel();
      } finally {
        preparation = null;
        if (ownsScan) {
          ownsScan = false;
          internalCancelStaleSigninScan = null;
          internalSigninScanInFlight = false;
          internalPumpReadTasks();
        }
      }
    }

    internalCancelStaleSigninScan = () {
      if (!current()) finishScan();
    };
    try {
      preparation = await _prepareSigninScan(writer, current, () {
        preparedNetwork = internalNetworkRevision;
      });
      if (preparation == null || !current()) return false;
      final String? raw;
      try {
        raw = await scan();
      } on UiError {
        rethrow;
      } on Object {
        throw _signinScanError(UbaaErrorCode.unsupported);
      }
      if (raw == null || !current()) return false;
      final qrContent = raw;
      final ScannedSigninQr qr;
      try {
        qr = writer.parseSigninScanQr(qrContent);
      } on BackendException catch (error) {
        throw _signinScanError(error.code);
      } on Object {
        throw _signinScanError(UbaaErrorCode.internalError);
      }
      if (qr.courseId != target && !await confirmMismatch()) return false;
      if (!current()) return false;
      final accepted = await internalUserSchoolAction(
        () => internalWriteCoordinator.runConfirmedBatch(() async {
          if (!current()) return false;
          try {
            if (!await preparation!.submit(qrContent)) {
              throw const BackendException(UbaaErrorCode.businessRejected);
            }
          } on BackendException catch (error) {
            throw _signinScanError(error.code);
          } on Object {
            throw _signinScanError(UbaaErrorCode.internalError);
          }
          return true;
        }),
      );
      if (!accepted || !current()) return false;
      // 提交前的轮询可能返回旧状态。成功后始终启动新的今日列表读取。
      _signinStatusRead.clear();
      try {
        await _signinStatusRead.joinOrStart(_readLatestSignin);
      } on Object {
        // 回读失败不改变学校已确认的签到结果。
      }
      return current();
    } finally {
      finishScan();
    }
  }

  Future<SigninScanPreparation?> _prepareSigninScan(
    SigninScanBackend writer,
    bool Function() current,
    void Function() captureNetwork,
  ) async {
    if (!await _ensureSigninScanSession(current, force: false)) return null;
    captureNetwork();
    try {
      try {
        return await writer.prepareSigninScan();
      } on BackendException catch (error) {
        if (!current()) return null;
        if (_isIbuaaNativeSessionUnavailable(error)) {
          if (writer is! IbuaaReauthBackend) rethrow;
          final reauthenticated = await _reauthenticateIbuaa(
            writer as IbuaaReauthBackend,
            current,
          );
          if (!current()) return null;
          if (!reauthenticated) rethrow;
          captureNetwork();
          try {
            return await writer.prepareSigninScan();
          } on BackendException catch (retryError) {
            if (!current()) return null;
            if (_isIbuaaNativeSessionUnavailable(retryError) ||
                retryError.code != UbaaErrorCode.authenticationRequired ||
                retryError.accountMismatch ||
                !internalHasScheduledTargetRecovery) {
              rethrow;
            }
            internalRecordSessionExpired(
              FeatureId.signin,
              retryError.resolvedRoute,
            );
            internalFeatureRecoveryStates[FeatureId.signin] =
                SessionRecoveryStatus.needsLogin;
          }
        } else {
          if (error.code != UbaaErrorCode.authenticationRequired ||
              error.accountMismatch ||
              !internalHasScheduledTargetRecovery) {
            rethrow;
          }
          internalRecordSessionExpired(FeatureId.signin, error.resolvedRoute);
          internalFeatureRecoveryStates[FeatureId.signin] =
              SessionRecoveryStatus.needsLogin;
        }
      }
      if (!await _ensureSigninScanSession(current, force: true)) return null;
      captureNetwork();
      return await writer.prepareSigninScan();
    } on BackendException catch (error) {
      if (!current()) return null;
      throw UbaaErrorMapper.fromException(error);
    }
  }

  /// 恢复过程只核验签到所需路线，不持有写入占用或提交签到。
  Future<bool> _ensureSigninScanSession(
    bool Function() current, {
    bool force = false,
  }) async {
    try {
      await internalAwaitNetworkReady();
      if (!current()) return false;
      await internalScheduleReadAuthentication(
        FeatureId.signin,
        ReadPriority.urgent,
        current,
        force: force,
      );
    } on ReadCancelled {
      return false;
    } on BackendException catch (error) {
      if (!current()) return false;
      throw UbaaErrorMapper.fromException(error);
    }
    return current();
  }

  bool _isIbuaaNativeSessionUnavailable(BackendException error) =>
      error.code == UbaaErrorCode.authenticationRequired &&
      !error.accountMismatch &&
      error.diagnostic?.isIbuaaNativeSessionUnavailable == true;

  Future<bool> _reauthenticateIbuaa(
    IbuaaReauthBackend backend,
    bool Function() current,
  ) async {
    if (internalCurrentSessionGrant != null) return false;
    final epoch = internalLifecycleEpoch;
    final credentialRevision = internalLoginCredentialRevision;
    final store = internalLocalAccountStore;
    final snapshot = internalSharedAccountSnapshot;
    if (store is SecureLocalAccountStore) {
      if (snapshot == null ||
          !snapshot.state.canRestore ||
          !await store.validate(snapshot, authoritative: true)) {
        return false;
      }
      if (!current()) return false;
    }
    final input = await internalApprovedRecoveryInput(epoch);
    if (!current() ||
        input == null ||
        credentialRevision != internalLoginCredentialRevision) {
      return false;
    }
    if (store is SecureLocalAccountStore) {
      if (!await store.validate(snapshot!, authoritative: true)) return false;
      if (!current()) return false;
    }
    await backend.reauthenticateIbuaa(input);
    return current();
  }
}

UiError _signinScanError(UbaaErrorCode code) =>
    _signinScanErrors[code] ?? UbaaErrorMapper.fromCode(code);

const _signinScanErrors = {
  UbaaErrorCode.authenticationRequired: UiError(
    code: UbaaErrorCode.authenticationRequired,
    title: '签到需要重新认证',
    message: '签到所需的登录会话不可用，请重新登录后再扫码。仍可使用左侧二维码按钮。',
  ),
  UbaaErrorCode.outcomeUnknown: UiError(
    code: UbaaErrorCode.outcomeUnknown,
    title: '签到结果待核对',
    message: '请刷新今日课程核对签到结果，再决定是否重新扫码。',
  ),
  UbaaErrorCode.invalidInput: UiError(
    code: UbaaErrorCode.invalidInput,
    title: '二维码无效',
    message: '该二维码不含有效的 iClass 签到信息',
  ),
  UbaaErrorCode.businessRejected: UiError(
    code: UbaaErrorCode.businessRejected,
    title: '签到未成功',
    message: '学校未接受本次签到，请核对课程和签到时间。',
  ),
  UbaaErrorCode.unsupported: UiError(
    code: UbaaErrorCode.unsupported,
    title: '扫码不可用',
    message: '当前无法扫码，仍可使用左侧二维码按钮。',
  ),
};
