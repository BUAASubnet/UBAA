import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/app_service_host.dart';
import 'package:ubaa_app/ubaa_app.dart' show DiagnosticCalls;
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

/// 宿主应用服务设置页控件与更新/公告弹窗协调器。
final class HostAppServicePopups {
  HostAppServicePopups({
    this.diagnostics,
    required PreferenceValues preferences,
    required GlobalKey<NavigatorState> navigatorKey,
    required GlobalKey<ScaffoldMessengerState> messengerKey,
    required Future<bool> Function(Uri url) openExternalUrl,
    required ({bool Function() isDisposed, bool Function() isBackgrounded})
    lifecycle,
    VoidCallback? onChanged,
    AppBootstrapBackend? appService,
  }) : _preferences = preferences,
       _navigatorKey = navigatorKey,
       _messengerKey = messengerKey,
       _openExternalUrl = openExternalUrl,
       _isDisposed = lifecycle.isDisposed,
       _isBackgrounded = lifecycle.isBackgrounded,
       _onChanged = onChanged,
       _appService = appService {
    unawaited(_loadUpdateReminder());
    if (_appService != null) {
      unawaited(_readInitialState());
    }
  }

  static const _updateReminderKey = 'flutter.ubaa.update_reminder';

  final LocalDiagnostics? diagnostics;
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

  AppServiceView _view = AppServiceView.unavailable(
    bundledPrivacyPolicy.version,
  );
  int _viewEpoch = 0;
  bool _updateReminderLoaded = false;
  bool _popupOpen = false;
  bool _updatePromptOpen = false;
  bool _updateRequiredReported = false;
  bool _requiredPromptShown = false;
  String? _requiredMinimumVersion;
  String? _snoozedUpdateVersion;
  DateTime? _updateReminderAt;
  Timer? _updateReminderTimer;

  AppServiceView get view => _view;

  void applyView(AppServiceView next) => _setView(next);

  void _setView(AppServiceView next) {
    if (_isDisposed()) return;
    _viewEpoch++;
    if (_view.update?.gateActive == true && next.update?.gateActive != true) {
      _requiredMinimumVersion = null;
      _requiredPromptShown = false;
      _updateRequiredReported = false;
    }
    final minimum = next.update?.minSupportedVersion;
    if (next.update?.gateActive == true &&
        minimum != null &&
        minimum.isNotEmpty) {
      if (_requiredMinimumVersion != null &&
          _requiredMinimumVersion != minimum) {
        _requiredPromptShown = false;
      }
      _requiredMinimumVersion = minimum;
    }
    _view = next;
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

  Future<void> _agreePrivacy() async {
    final service = _appService;
    if (service == null) throw StateError('应用服务不可用');
    final next = await service.agreeAppService();
    _setView(next);
    if (next.consent != AppServiceConsent.agreed) {
      throw StateError('同意未保存');
    }
  }

  Future<void> _declinePrivacy() async {
    final service = _appService;
    if (service == null) throw StateError('应用服务不可用');
    final next = await service.enterBasicAppService();
    _setView(next);
    if (next.consent != AppServiceConsent.basic) {
      throw StateError('选择未保存');
    }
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

  Future<void> _dismissUpdateAvailable() async {
    final service = _appService;
    final version = _view.update?.latestVersion;
    if (service == null || version == null) return;
    try {
      _setView(await service.dismissAppUpdateAvailable(version));
    } on Object catch (error, stack) {
      _recordFailure(error, stack);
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

  AppServiceControls? get controls {
    if (!_view.available) return null;
    return AppServiceControls(
      view: _view,
      policy: bundledPrivacyPolicy,
      onAgree: _agreePrivacy,
      onDecline: _declinePrivacy,
      onTelemetryChanged: _setProductTelemetry,
    );
  }

  AppServiceNotices? get notices {
    if (!_view.available) return null;
    final update = _view.update;
    final banners = _activeAnnouncements(AppAnnouncementLevel.banner);
    final candidate = AppServiceNotices(
      update: update,
      banners: banners,
      onOpenUrl: openUrl,
      onDismissUpdate: _dismissUpdateAvailable,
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
          !context.mounted)
        return;
      final update = _view.update;
      if (!_updateRequiredReported && update?.gateActive != true) return;
      _updateRequiredReported = false;
      if (_requiredPromptShown) return;
      _requiredPromptShown = true;
      final url = update?.url;
      if (await uiShowUpdateRequired(context, canUpdate: url != null) &&
          url != null)
        await openUrl(url);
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

  Future<void> _snoozeUpdate(String version) async {
    _snoozedUpdateVersion = version;
    _updateReminderAt = DateTime.now().add(const Duration(hours: 1));
    _scheduleUpdateReminder();
    try {
      await _preferences.write(
        _updateReminderKey,
        '$version\n${_updateReminderAt!.toIso8601String()}',
      );
    } on Object catch (error, stack) {
      _recordFailure(error, stack);
      // 保存失败时，本次运行仍保持一小时的提醒间隔。
    }
  }

  /// 新版本优先，弹窗级公告逐条显示，更新关闭后一小时再提醒，公告确认后保存已读状态。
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
        !update.availableDismissed &&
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
    final go = await uiShowReleaseNotes(
      context,
      version: version,
      notes: current.releaseNotes,
      canUpdate: current.url != null,
    );
    if (_isDisposed()) return false;
    await _snoozeUpdate(version);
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
  }
}
