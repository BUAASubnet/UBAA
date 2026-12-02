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

  Widget _buildStartup() => switch (_startupFailure) {
    null => UbaaBootSplash(themeMode: _themeMode, accent: _accent),
    (:final error, :final stage) => startupApplication(
      themeMode: _themeMode,
      accent: _accent,
      reportExporter: widget.diagnosticReportExporter,
      openLink: (widget.appInformation ?? SystemAppInformation()).open,
      home: StartupFailure(
        error: error,
        diagnostics: _diagnostics,
        stage: stage,
        onRetry: () => unawaited(_openBackend()),
      ),
    ),
  };
}
