part of 'ubaa_app_host.dart';

extension _BackendStartup on _UbaaAppHostState {
  Future<void> _openBackend() async {
    final generation = ++_startupGeneration;
    _updateStartup(() => _startupFailure = null);
    var stage = DiagnosticInitializationStage.backendOpen;
    try {
      final BridgeAdapter adapter;
      if (widget.backendFactory case final factory?) {
        adapter = await Future<BridgeAdapter>.sync(factory);
      } else {
        adapter = const LiveBridgeAdapter();
      }
      final appServiceResult = _usesSyntheticBackend
          ? null
          : await openConfiguredAppServiceDetailed(
              configDirectory: defaultConfigDirectory(),
              surface: Surface.gui,
              release: kReleaseMode,
              pendingHostPrivacy: true,
              readVersion:
                  (widget.appInformation ?? SystemAppInformation()).version,
            );
      if (appServiceResult?.status == AppServiceOpenStatus.timedOut) {
        debugPrint('app_service startup timed out; continuing without it');
      }
      final appService = appServiceResult?.service;
      if (_disposed || generation != _startupGeneration) return;
      stage = DiagnosticInitializationStage.backendInstall;
      _installBridge(
        adapter,
        createSession: () => AppSession(
          diagnostics: _diagnostics,
          configDir: _usesSyntheticBackend
              ? 'synthetic'
              : defaultConfigDirectory(),
          bridge: adapter,
          localAccountStore: widget.localAccountStore,
          credentialVault: widget.credentialVault,
          appService: appService,
        ),
        appService: appService == null
            ? null
            : BridgeAppServiceBackend(appService),
      );
      _updateStartup(() {});
    } on Object catch (error, stackTrace) {
      if (_disposed || generation != _startupGeneration) return;
      _readySession = null;
      _updateStartup(
        () => _startupFailure = (
          error: recordStartupError(_diagnostics, stage, error, stackTrace),
          stage: stage,
        ),
      );
    }
  }

  Widget _buildStartupHome() => switch (_startupFailure) {
    null => const UbaaSplashView(),
    (:final error, :final stage) => StartupFailure(
      error: error,
      diagnostics: _diagnostics,
      stage: stage,
      onRetry: () => unawaited(_openBackend()),
    ),
  };
}
