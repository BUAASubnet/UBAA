part of 'ubaa_app_host.dart';

extension _BackendStartup on _UbaaAppHostState {
  Future<UbaaBackend> _createBackend() => createProductionBackend(
    openAppService: (directory) => openConfiguredAppService(
      configDirectory: directory,
      surface: BridgeAppServiceSurface.gui,
      release: kReleaseMode,
      pendingHostPrivacy: true,
      readVersion: (widget.appInformation ?? SystemAppInformation()).version,
    ),
  );

  Future<void> _openBackend() async {
    final generation = ++_startupGeneration;
    _updateStartup(() => _startupFailure = null);
    UbaaBackend? opened;
    var stage = DiagnosticInitializationStage.backendOpen;
    try {
      final factory = widget.backendFactory ?? _createBackend;
      opened = await Future<UbaaBackend>.sync(factory);
      if (_disposed || generation != _startupGeneration) {
        if (opened is BackendLifecycle)
          await (opened as BackendLifecycle).dispose();
        return;
      }
      if (opened is UnavailableBackend) {
        throw InitializationException(opened.failure);
      }
      stage = DiagnosticInitializationStage.backendInstall;
      _installBackend(opened);
      _updateStartup(() {});
    } on Object catch (error, stackTrace) {
      if (opened is BackendLifecycle) {
        try {
          await (opened as BackendLifecycle).dispose();
        } on Object {
          /* 保留原始分类。 */
        }
      }
      if (_disposed || generation != _startupGeneration) return;
      _readyController?.dispose();
      _readyController = null;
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
