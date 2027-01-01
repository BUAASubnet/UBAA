import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/app_service_host.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ubaa_app.dart' show DiagnosticCalls;
import 'package:ubaa_app/ui.dart';

import 'telemetry_recorder.dart';

/// 宿主应用服务设置页控件、更新控制器与更新/公告弹窗协调器。
final class HostAppServicePopups {
  HostAppServicePopups({
    this.diagnostics,
    this.telemetry,
    required PreferenceValues preferences,
    required GlobalKey<NavigatorState> navigatorKey,
    required GlobalKey<ScaffoldMessengerState> messengerKey,
    required Future<bool> Function(Uri url) openExternalUrl,
    required ({bool Function() isDisposed, bool Function() isBackgrounded})
    lifecycle,
    VoidCallback? onChanged,
    AppBootstrapBackend? appService,
    AppUpdateController? updateController,
    Future<String?> Function()? loadVersion,
  }) : _preferences = preferences,
       _navigatorKey = navigatorKey,
       _messengerKey = messengerKey,
       _openExternalUrl = openExternalUrl,
       _isDisposed = lifecycle.isDisposed,
       _isBackgrounded = lifecycle.isBackgrounded,
       _onChanged = onChanged,
       _appService = appService,
       _loadVersion = loadVersion {
    if (updateController != null) {
      _updater = updateController;
      _ownsUpdater = false;
    } else if (appService case final AppUpdateBackend updateBackend) {
      _updater = AppUpdateController(
        diagnostics: diagnostics,
        telemetry: telemetry,
        backend: updateBackend,
        preferences: preferences,
        openExternal: openExternalUrl,
      );
      _ownsUpdater = true;
    }
    _updater?.addListener(_onUpdaterChanged);
    unawaited(_loadUpdateReminder());
    if (_appService != null) {
      unawaited(_readInitialState());
    }
  }

  static const _updateReminderKey = 'flutter.ubaa.update_reminder';

  final LocalDiagnostics? diagnostics;
  final HostTelemetryRecorder? telemetry;
  void _recordFailure(Object error, StackTrace stack) {
    if (!_isDisposed()) {
      diagnostics?.capture(
        DiagnosticOperation.appService,
        error,
        stack,
        background: true,
      );
    }
  }

  final PreferenceValues _preferences;
  final GlobalKey<NavigatorState> _navigatorKey;
  final GlobalKey<ScaffoldMessengerState> _messengerKey;
  final Future<bool> Function(Uri url) _openExternalUrl;
  final bool Function() _isDisposed;
  final bool Function() _isBackgrounded;
  final VoidCallback? _onChanged;
  final AppBootstrapBackend? _appService;
  final Future<String?> Function()? _loadVersion;
  AppUpdateController? _updater;
  bool _ownsUpdater = false;

  AppServiceView _view = AppServiceView.unavailable(
    bundledPrivacyPolicy.version,
  );
  int _viewEpoch = 0;
  bool _erasing = false;
  bool _updateReminderLoaded = false;
  bool _popupOpen = false;
  bool _updatePromptOpen = false;
  bool _updateRequiredReported = false;
  bool _requiredPromptShown = false;
  String? _requiredMinimumVersion;
  String? _snoozedUpdateVersion;
  String? _readyPromptedVersion;
  DateTime? _updateReminderAt;
  Timer? _updateReminderTimer;

  AppServiceView get view => _view;
  AppUpdateController? get updater => _updater;

  void _onUpdaterChanged() {
    if (_isDisposed()) return;
    final updater = _updater;
    final readyVersion = updater?.update?.latestVersion;
    if (updater != null &&
        updater.isReadyToInstall &&
        readyVersion != null &&
        readyVersion != _readyPromptedVersion) {
      // 预下载或下载校验完成后允许即刻提示一次零等待安装。
      if (_snoozedUpdateVersion == readyVersion) {
        _snoozedUpdateVersion = null;
        _updateReminderAt = null;
        _updateReminderTimer?.cancel();
      }
      _onChanged?.call();
      sync();
      return;
    }
    _onChanged?.call();
  }

  void applyView(AppServiceView next) => _setView(next);

  void _setView(AppServiceView next, {bool preserveRunning = true}) {
    if (_isDisposed()) return;
    final resolved =
        preserveRunning &&
            _erasing &&
            next.erase != AppServiceEraseStatus.running
        ? next.withEraseStatus(AppServiceEraseStatus.running)
        : next;
    _viewEpoch++;
    if (_view.update?.gateActive == true &&
        resolved.update?.gateActive != true) {
      _requiredMinimumVersion = null;
      _requiredPromptShown = false;
      _updateRequiredReported = false;
    }
    final minimum = resolved.update?.minSupportedVersion;
    if (resolved.update?.gateActive == true &&
        minimum != null &&
        minimum.isNotEmpty) {
      if (_requiredMinimumVersion != null &&
          _requiredMinimumVersion != minimum) {
        _requiredPromptShown = false;
      }
      _requiredMinimumVersion = minimum;
    }
    _view = resolved;
    final updater = _updater;
    if (updater != null) {
      unawaited(updater.syncView(resolved));
    }
    _onChanged?.call();
    sync();
  }

  Future<void> _readInitialState() async {
    final service = _appService;
    if (service == null || _isDisposed()) return;
    final epoch = _viewEpoch;
    try {
      final state = await service.appServiceState();
      if (_viewEpoch == epoch) _setView(state);
    } on Object catch (error, stack) {
      _recordFailure(error, stack);
      // 初始读取失败保留默认不可用状态，等待后续刷新。
    }
  }

  /// 主动从应用服务拉取最新版本更新与公告配置，失败时保留已缓存状态。
  Future<void> refresh({required bool force}) async {
    final service = _appService;
    if (service == null || _isDisposed()) return;
    try {
      await service.refreshAppBootstrap(force: force);
    } on Object catch (error, stack) {
      _recordFailure(error, stack);
      // 网络失败仍回读本机已保存的门控与公告配置。
    }
    if (_isDisposed()) return;
    try {
      final state = await service.appServiceState();
      _setView(state);
    } on Object catch (error, stack) {
      _recordFailure(error, stack);
      // 忽略本机状态读取异常，不影响主业务。
    }
  }

  Future<void> onAppResumed() async {
    if (_isDisposed()) return;
    await _updater?.onAppResumed();
  }

  Future<void> onNetworkChanged() async {
    if (_isDisposed()) return;
    await _updater?.onNetworkChanged();
  }

  Future<void> _setProductTelemetry(bool enabled) async {
    final service = _appService;
    if (service == null) throw StateError('应用服务不可用');
    try {
      final next = await service.setAppServiceTelemetry(enabled);
      _setView(next);
      if (next.telemetryEnabled != enabled) throw StateError('开关未保存');
    } on Object catch (error, stack) {
      if (_isDisposed() || diagnostics == null) rethrow;
      throw diagnostics!.capture(DiagnosticOperation.appService, error, stack);
    }
  }

  Future<AppServiceEraseOutcome> _eraseTelemetry() async {
    final service = _appService;
    if (service == null) throw StateError('应用服务不可用');
    if (_erasing || _view.erase == AppServiceEraseStatus.running) {
      return AppServiceEraseOutcome.unavailable;
    }
    final wasPending = _view.erase == AppServiceEraseStatus.pending;
    final previousErase = _view.erase;
    _erasing = true;
    _setView(
      _view.withEraseStatus(AppServiceEraseStatus.running),
      preserveRunning: false,
    );
    try {
      if (wasPending) {
        final AppServiceView latest;
        try {
          latest = await service.appServiceState();
        } on Object catch (error, stack) {
          _recordFailure(error, stack);
          _erasing = false;
          if (!_isDisposed()) {
            _setView(
              _view.withEraseStatus(AppServiceEraseStatus.pending),
              preserveRunning: false,
            );
          }
          return AppServiceEraseOutcome.pending;
        }
        if (_isDisposed()) return AppServiceEraseOutcome.unavailable;
        if (latest.erase != AppServiceEraseStatus.pending) {
          // 后台同步已完成删除（可能已轮换 install_id），不再重复发起擦除。
          _erasing = false;
          _setView(latest, preserveRunning: false);
          return AppServiceEraseOutcome.succeeded;
        }
      }
      final outcome = await service.eraseAppService();
      if (_isDisposed()) return outcome;
      try {
        final next = await service.appServiceState();
        _erasing = false;
        _setView(next, preserveRunning: false);
      } on Object catch (error, stack) {
        _recordFailure(error, stack);
        _erasing = false;
        _setView(
          _view.withEraseStatus(
            outcome == AppServiceEraseOutcome.pending
                ? AppServiceEraseStatus.pending
                : outcome == AppServiceEraseOutcome.succeeded
                ? AppServiceEraseStatus.idle
                : previousErase,
          ),
          preserveRunning: false,
        );
      }
      return outcome;
    } on Object catch (error, stack) {
      if (!_isDisposed()) {
        try {
          final next = await service.appServiceState();
          _erasing = false;
          _setView(next, preserveRunning: false);
        } on Object {
          _erasing = false;
          // 异常且回读失败时不回滚成 idle，避免遮盖可能已落盘的 pending 状态。
          _setView(
            _view.withEraseStatus(
              previousErase == AppServiceEraseStatus.idle
                  ? AppServiceEraseStatus.pending
                  : previousErase,
            ),
            preserveRunning: false,
          );
        }
      }
      if (_isDisposed() || diagnostics == null) rethrow;
      throw diagnostics!.capture(DiagnosticOperation.appService, error, stack);
    } finally {
      _erasing = false;
    }
  }

  Future<void> _markAnnouncementRead(String id) async {
    final service = _appService;
    if (service == null) return;
    try {
      _setView(await service.markAppAnnouncementRead(id));
    } on Object catch (error, stack) {
      _recordFailure(error, stack);
    }
  }

  List<AppAnnouncement> _activeAnnouncements(AppAnnouncementLevel level) {
    final now = DateTime.now();
    return [
      for (final item in _view.announcements)
        if (item.level == level &&
            !now.isBefore(item.startsAt) &&
            (item.endsAt == null || now.isBefore(item.endsAt!)))
          item,
    ];
  }

  AppUpdateControls? get updateControls {
    final updater = _updater;
    if (!_view.available || updater == null) return null;
    return AppUpdateControls(
      listenable: updater,
      readState: () => _snapshotFrom(updater),
      onCheckNow: () async {
        final checked = await updater.checkNow();
        if (checked != null && !_isDisposed()) {
          _view = checked;
          _onChanged?.call();
        }
      },
      onTriggerUpdate: updater.triggerUpdateAction,
      onStartDownload: ({bool useMirror = false}) =>
          updater.startDownload(useMirror: useMirror),
      onCancelDownload: updater.cancelDownload,
      onOpenPermissionSettings: updater.openInstallPermissionSettings,
      onOpenExternalUrl: openUrl,
      onSetAutoPrefetchOnWifi: updater.setAutoPrefetchOnWifi,
      onShowStoreUpdateDialog: updater.isHarmonyStore
          ? updater.showStoreUpdateDialog
          : null,
      isHarmonyStore: updater.isHarmonyStore,
      loadCurrentVersion: _loadVersion,
    );
  }

  AppUpdateUiSnapshot _snapshotFrom(AppUpdateController updater) =>
      AppUpdateUiSnapshot(
        stage: switch (updater.stage) {
          AppUpdateStage.idle => AppUpdateUiStage.idle,
          AppUpdateStage.checking => AppUpdateUiStage.checking,
          AppUpdateStage.upToDate => AppUpdateUiStage.upToDate,
          AppUpdateStage.checkFailed => AppUpdateUiStage.checkFailed,
          AppUpdateStage.available => AppUpdateUiStage.available,
          AppUpdateStage.downloading => AppUpdateUiStage.downloading,
          AppUpdateStage.verifying => AppUpdateUiStage.verifying,
          AppUpdateStage.readyToInstall => AppUpdateUiStage.readyToInstall,
          AppUpdateStage.awaitingPermission =>
            AppUpdateUiStage.awaitingPermission,
          AppUpdateStage.installing => AppUpdateUiStage.installing,
          AppUpdateStage.installFailed => AppUpdateUiStage.installFailed,
        },
        update: updater.update ?? _view.update,
        asset: updater.asset,
        supportsDirectUpdate: updater.supportsDirectUpdate,
        autoPrefetchOnWifi: updater.autoPrefetchOnWifi,
        downloadedBytes: updater.downloadedBytes,
        totalBytes: updater.totalBytes,
        speedBytesPerSec: updater.speedBytesPerSec,
        activeSource: updater.activeSource,
        isBackgroundPrefetch: updater.isBackgroundPrefetch,
        downloadError: updater.downloadError,
        canFallbackMirror: updater.canFallbackMirror,
        checkError: updater.checkError,
        installError: updater.installError,
        issueId: updater.issueId,
        installNotice: updater.installNotice,
        hasAttentionBadge: updater.hasAttentionBadge,
      );

  AppServiceControls? get controls {
    if (!_view.available) return null;
    return AppServiceControls(
      view: _view,
      onTelemetryChanged: _setProductTelemetry,
      onEraseTelemetry: _eraseTelemetry,
      update: updateControls,
    );
  }

  AppServiceNotices? get notices {
    if (!_view.available) return null;
    final update = _view.update;
    final banners = _activeAnnouncements(AppAnnouncementLevel.banner);
    final candidate = AppServiceNotices(
      update: update,
      updateControls: updateControls,
      banners: banners,
      onOpenUrl: openUrl,
      onDismissAnnouncement: _markAnnouncementRead,
    );
    return candidate.isEmpty ? null : candidate;
  }

  Future<void> openUrl(Uri url) async {
    var opened = false;
    try {
      opened = await _openExternalUrl(url);
    } on Object catch (error, stack) {
      _recordFailure(error, stack);
      opened = false;
    }
    if (opened || _isDisposed()) return;
    if (_messengerKey.currentState case final messenger?) {
      UbaaFeedback.showOn(
        messenger,
        '未能打开浏览器，请稍后重试',
        kind: UbaaFeedbackKind.error,
      );
    }
  }

  /// 被版本门控阻止访问学校时提示强制更新。
  Future<void> showUpdateRequiredPrompt() async {
    _updateRequiredReported = true;
    sync();
  }

  Future<void> _presentRequiredUpdate() async {
    try {
      if (_updateRequiredReported && _view.update?.gateActive != true) {
        await refresh(force: false);
      }
      final context = _navigatorKey.currentContext;
      if (_isDisposed() ||
          _isBackgrounded() ||
          context == null ||
          !context.mounted) {
        return;
      }
      final update = _view.update;
      if (!_updateRequiredReported && update?.gateActive != true) return;
      _updateRequiredReported = false;
      if (_requiredPromptShown) return;
      _requiredPromptShown = true;
      if (updateControls case final controls?) {
        await uiShowUpdateDialog(
          context,
          controls: controls,
          requiredUpdate: true,
        );
        return;
      }
      final url = update?.url;
      if (await uiShowUpdateRequired(context, canUpdate: url != null) &&
          url != null) {
        await openUrl(url);
      }
    } finally {
      _updatePromptOpen = false;
      if (_navigatorKey.currentContext != null) sync();
    }
  }

  Future<void> _loadUpdateReminder() async {
    try {
      final saved = await _preferences.read(_updateReminderKey);
      final parts = saved?.split('\n');
      if (parts != null && parts.length == 2) {
        _snoozedUpdateVersion = parts[0];
        _updateReminderAt = DateTime.tryParse(parts[1]);
      }
    } on Object catch (error, stack) {
      _recordFailure(error, stack);
      // 忽略损坏的更新提醒时间戳。
    }
    if (_isDisposed()) return;
    _updateReminderLoaded = true;
    _scheduleUpdateReminder();
    sync();
  }

  void _scheduleUpdateReminder() {
    _updateReminderTimer?.cancel();
    final at = _updateReminderAt;
    if (_isDisposed() || at == null || !DateTime.now().isBefore(at)) return;
    _updateReminderTimer = Timer(at.difference(DateTime.now()), sync);
  }

  Future<void> _snoozeUpdate(AppUpdateView update, String version) async {
    final cooldown =
        _updater?.reminderCooldown(update) ??
        Duration(hours: (update.firstSeenAgeHours ?? 0) >= 72 ? 12 : 24);
    _snoozedUpdateVersion = version;
    _updateReminderAt = DateTime.now().add(cooldown);
    _scheduleUpdateReminder();
    try {
      await _preferences.write(
        _updateReminderKey,
        '$version\n${_updateReminderAt!.toIso8601String()}',
      );
    } on Object catch (error, stack) {
      _recordFailure(error, stack);
      // 保存失败时，本次运行仍保持梯度提醒间隔。
    }
  }

  /// 新版本优先，弹窗级公告逐条显示；提醒间隔按滞后时长在 24h 与 12h 间动态收敛。
  void sync() {
    if (_isDisposed() ||
        !_updateReminderLoaded ||
        _isBackgrounded() ||
        _popupOpen ||
        _updatePromptOpen) {
      return;
    }
    final update = _view.update;
    if (_updateRequiredReported || update?.gateActive == true) {
      if (!_requiredPromptShown) {
        _updatePromptOpen = true;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => unawaited(_presentRequiredUpdate()),
        );
        WidgetsBinding.instance.ensureVisualUpdate();
        return;
      }
      _updateRequiredReported = false;
    }
    final version = update?.latestVersion;
    final showUpdate =
        update != null &&
        !update.gateActive &&
        update.status == AppUpdateStatus.updateAvailable &&
        version != null &&
        !(version == _snoozedUpdateVersion &&
            _updateReminderAt != null &&
            DateTime.now().isBefore(_updateReminderAt!));
    final nextPopup = _activeAnnouncements(
      AppAnnouncementLevel.popup,
    ).firstOrNull;
    if (!showUpdate && nextPopup == null) return;
    _popupOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      var continueQueue = false;
      try {
        final context = _navigatorKey.currentContext;
        if (_isDisposed() || context == null || !context.mounted) return;
        if (showUpdate) {
          continueQueue = await _presentUpdateDialog(context, version);
        } else if (nextPopup != null) {
          continueQueue = await _presentAnnouncementDialog(context, nextPopup);
        }
      } finally {
        _popupOpen = false;
        if (!_isDisposed() && continueQueue) sync();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<bool> _presentUpdateDialog(
    BuildContext context,
    String version,
  ) async {
    final current = _view.update;
    if (current?.latestVersion != version ||
        current?.status != AppUpdateStatus.updateAvailable ||
        current!.gateActive) {
      return true;
    }
    if (_updater?.isReadyToInstall == true) {
      _readyPromptedVersion = version;
    }
    if (updateControls case final controls?) {
      await uiShowUpdateDialog(context, controls: controls);
      if (_isDisposed()) return false;
      await _snoozeUpdate(current, version);
      return true;
    }
    final go = await uiShowReleaseNotes(
      context,
      version: version,
      notes: current.releaseNotes,
      canUpdate: current.url != null,
    );
    if (_isDisposed()) return false;
    await _snoozeUpdate(current, version);
    if (go && current.url != null) await openUrl(current.url!);
    return true;
  }

  Future<bool> _presentAnnouncementDialog(
    BuildContext context,
    AppAnnouncement item,
  ) async {
    final active = _activeAnnouncements(AppAnnouncementLevel.popup);
    if (!active.any((a) => a.id == item.id)) return true;
    final link = item.linkUrl;
    final confirmed = await uiShowAnnouncement(
      context,
      item,
      onOpenLink: link == null ? null : () => unawaited(openUrl(link)),
    );
    if (confirmed && !_isDisposed()) {
      await _markAnnouncementRead(item.id);
      return !_activeAnnouncements(
        AppAnnouncementLevel.popup,
      ).any((a) => a.id == item.id);
    }
    return false;
  }

  void dispose() {
    _updateReminderTimer?.cancel();
    _updater?.removeListener(_onUpdaterChanged);
    if (_ownsUpdater) _updater?.dispose();
  }
}
