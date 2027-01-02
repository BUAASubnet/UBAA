part of 'shell.dart';

extension UbaaShellReminders on _UbaaMainShellState {
  YgdkReminderSettings? get _effectiveReminder =>
      !featureAudience(FeatureId.ygdk).matches(_accountScope)
      ? const YgdkReminderSettings(enabled: false)
      : _reminderSettings == null
      ? null
      : effectiveYgdkReminder(_reminderSettings!, _ygdkSchedule.hasPe);

  void _checkYgdkSchedule() => unawaited(
    _ygdkSchedule.update(
      owner:
          _host.cacheAccountId ??
          _host.user?.accountScope ??
          _host.user?.username,
      epoch: (_host.agendaEpoch, _host.businessCacheEpoch),
      service: _host.agenda.service,
      term: _host.agenda.term,
      now: (_host.homeClock ?? clock).now(),
      changed: () {
        if (mounted) _updateShell(_publishReminder);
      },
    ),
  );

  void _publishReminder() {
    final value = _effectiveReminder;
    if (value == null) return;
    _publishedReminderEnabled = value.enabled;
    _host.publishYgdkReminder?.call(value);
    if (value.enabled) {
      final home = _effectiveHomeState;
      final weeks =
          home?.scheduleWeeks?.data?.data
              .where((w) => w.curWeek)
              .toList(growable: false) ??
          const <Week>[];
      final ygdk = home?.ygdk;
      final ygdkResult = ygdk?.data;
      if (weeks.length == 1 &&
          ygdk != null &&
          !ygdk.isBusy &&
          !ygdk.stale &&
          ygdk.issue == null &&
          ygdkResult != null &&
          ygdkResult.partialError == null) {
        _observeHomeProgress(weeks.single, ygdkResult.data);
      }
    }
  }

  Future<void> _loadReminderSettings() async {
    final revision = _reminderRevision;
    final load = _host.loadYgdkReminder;
    if (load == null) {
      _reminderSettings = const YgdkReminderSettings();
      _publishReminder();
      return;
    }
    try {
      final value = await load();
      if (mounted && revision == _reminderRevision) {
        _updateShell(() => _reminderSettings = value);
        _publishReminder();
      }
    } on Object {
      if (mounted && revision == _reminderRevision) {
        _updateShell(() => _reminderError = '提醒设置读取失败');
      }
    }
  }

  Future<void> _saveReminderSettings(YgdkReminderSettings value) async {
    final save = _host.saveYgdkReminder;
    if (save == null) return;
    final before = _reminderSettings;
    final revision = ++_reminderRevision;
    _updateShell(() {
      _reminderSettings = value;
      _publishReminder();
      _reminderError = null;
    });
    try {
      await save(value);
    } on Object {
      if (mounted && revision == _reminderRevision) {
        _updateShell(() {
          _reminderSettings = before;
          _publishReminder();
          _reminderError = '提醒设置保存失败，请重试';
        });
      }
    }
  }

  void _setReminderEnabled(bool enabled) {
    final current = _reminderSettings;
    if (current != null) {
      unawaited(
        _saveReminderSettings(
          current.copyWith(enabled: enabled, manualEnabled: enabled),
        ),
      );
    }
  }

  void _onExternalYgdkReminderChanged() {
    final external = _host.ygdkReminderListenable?.value;
    if (!mounted || external == null) return;
    final currentOwner = _host.cacheAccountId;
    if (currentOwner != null && external.owner != currentOwner) return;
    if (_reminderSettings != external.settings) {
      _updateShell(() => _reminderSettings = external.settings);
    }
  }

  void _observeHomeProgress(Week week, YgdkOverview overview) {
    if (_effectiveReminder?.enabled != true) return;
    final next = observedReminderProgress(_reminderSettings, week, overview);
    if (next != null) unawaited(_saveReminderSettings(next));
  }
}
