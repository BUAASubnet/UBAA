import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/form_page.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/when.dart' show uiCampusNow, uiClock;
import '../../theme.dart';
import 'memories.dart';
import 'memory_editor.dart';
import 'study.dart';

/// 仅使用本机目标，按北京时间每天重新计算。没有进度时不假定从零开始。
String goalStep(AiMemory item, DateTime now) {
  final study = item.study!;
  final due = homeParseDate(study.dueDate ?? '');
  final progress = study.progress;
  if (due == null) return '今天选一个小步骤，完成后更新进度';
  final days = DateTime.utc(
    due.year,
    due.month,
    due.day,
  ).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
  if (days < 0) return '已过期 ${-days} 天，确认完成情况或调整期限';
  if (days == 0) return '今天到期，检查剩余任务并更新进度';
  if (progress == null) return '还有 $days 天，记录当前进度后再估算每日任务';
  return '含今天还有 ${days + 1} 天，今天建议推进 ${((100 - progress) / (days + 1)).ceil()} 个百分点';
}

/// 整个账号只有一个每日汇总。计时器只用于前台提示与跨日更新，不执行模型或业务操作。
final class GoalFollowUp extends ChangeNotifier {
  GoalFollowUp(this.scope, this.memories, this.open, this.preview) {
    scope.device.attach(refresh);
    if (memories case final AiMemoryEvents events) {
      _changes = events.changes.listen((_) => refresh());
    }
    _life = AppLifecycleListener(onResume: refresh);
    refresh();
  }
  final StudyReminderScope scope;
  final AiMemoryService memories;
  final VoidCallback open, preview;
  final generation = ValueNotifier(0);
  late final AppLifecycleListener _life;
  StreamSubscription<void>? _changes;
  Timer? _timer;
  bool _disposed = false;
  bool get current => !_disposed && scope.current();
  List<AiMemory> goals = const [];
  StudyAlarm? alarm;
  String? error;
  bool busy = false;
  DateTime today = uiCampusNow();

  void refresh() => _run();
  void configure(int? minute) => _run(configure: true, minute: minute);

  void _run({bool configure = false, int? minute}) {
    if (!current) return;
    final store = scope.device;
    unawaited(
      store
          .enqueue(() async {
            if (!current) return;
            busy = true;
            notifyListeners();
            try {
              if (configure) {
                error = null;
                if (minute == null) {
                  await store.replace(null);
                  await scope.save(null);
                  alarm = null;
                  goals = const [];
                  _timer?.cancel();
                  return;
                }
                if (alarm == null && !await store.authorize()) {
                  error = '请在系统设置中允许 UBAA 的系统通知权限，再开启提醒。';
                  return;
                }
                if (!current) return;
                await scope.save(store.alarm(minute, alarm));
              }
              if (current) await _reconcile();
            } on Object {
              goals = const [];
              _timer?.cancel();
              error = '未能更新提醒，请检查系统通知权限和个人记忆后重试。';
              if (current) await store.replace(null);
            } finally {
              busy = false;
              if (current) notifyListeners();
            }
          })
          .catchError((Object _) {
            if (current) {
              error = '系统通知暂时无法更新，请重试。';
              notifyListeners();
            }
          }),
    );
  }

  Future<void> _reconcile() async {
    final store = scope.device;
    final setting = await scope.read();
    if (!current) return;
    final token = await store.takeOpen();
    if (!current) return;
    alarm = setting;
    _timer?.cancel();
    final data = setting == null ? null : await memories.read();
    if (!current) return;
    goals = data != null && data.enabled ? activeGoals(data.items) : const [];
    error = null;
    if (data != null && !data.enabled) {
      await store.replace(null);
      await scope.save(null);
      alarm = null;
      error = '个人记忆未开启。请先在「管理目标」中开启，再设置提醒。';
      return;
    }
    if (goals.isEmpty || setting == null) {
      await store.replace(null);
      return;
    }
    if (!await store.replace(setting)) {
      await store.replace(null);
      await scope.save(null);
      goals = const [];
      alarm = null;
      error = '系统通知权限已关闭。请在系统设置中允许通知后重新开启。';
      return;
    }
    if (!current) return;
    today = uiCampusNow();
    final day = homeDateKey(today);
    final delta = setting.minute - today.hour * 60 - today.minute;
    final foreground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (!store.system &&
        foreground &&
        delta <= 0 &&
        delta > -15 &&
        setting.shown != day) {
      final shown = (minute: setting.minute, token: setting.token, shown: day);
      await scope.save(shown);
      if (!current) return;
      alarm = shown;
      preview();
    }
    final next = !store.system && delta > 0
        ? DateTime(today.year, today.month, today.day, 0, setting.minute)
        : DateTime(today.year, today.month, today.day + 1);
    _timer = Timer(next.difference(today), refresh);
    if (token == setting.token) open();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _life.dispose();
    unawaited(_changes?.cancel());
    scope.device.detach(refresh);
    generation.value++;
    generation.dispose();
    goals = const [];
    super.dispose();
  }
}

class GoalFollowUpPage extends StatelessWidget {
  const GoalFollowUpPage({
    required this.model,
    required this.courseHub,
    super.key,
  });
  final GoalFollowUp model;
  final CourseHubSnapshot Function()? courseHub;

  Future<void> _manage(BuildContext context, [AiMemory? goal]) async {
    if (!model.current) return;
    await showUiPage<bool>(
      context,
      fixedHeight: goal == null,
      builder: (_) => UiScopeBoundary(
        generation: model.generation,
        child: goal == null
            ? AiMemoriesPage(
                service: model.memories,
                generation: model.generation,
                courseHub: courseHub,
              )
            : AiMemoryEditor(
                generation: model.generation,
                service: model.memories,
                item: goal,
                courseHub: courseHub,
              ),
      ),
    );
    model.refresh();
  }

  Future<void> _pick(BuildContext context, int minute) async {
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minute ~/ 60, minute: minute % 60),
      builder: (_, child) =>
          UiScopeBoundary(generation: model.generation, child: child!),
    );
    if (time != null && model.current) {
      model.configure(time.hour * 60 + time.minute);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('目标跟进')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: model,
        builder: (context, _) {
          final alarm = model.alarm;
          final system = model.scope.device.system;
          return ListView(
            padding: UbaaTheme.pageInsets(context, top: 12, bottom: 20),
            children: [
              SwitchListTile(
                title: const Text('每天提醒我跟进目标'),
                value: alarm != null,
                subtitle: Text(
                  system
                      ? '每天合并为一条系统通知，不显示目标内容。'
                      : '此平台只在应用前台提醒。错过超过 15 分钟不补发。',
                ),
                onChanged: model.busy
                    ? null
                    : (enabled) => model.configure(enabled ? 19 * 60 : null),
              ),
              if (alarm != null)
                ListTile(
                  title: const Text('提醒时间（北京时间）'),
                  trailing: Text(
                    uiClock(DateTime(2000, 1, 1, 0, alarm.minute)),
                  ),
                  onTap: model.busy ? null : () => _pick(context, alarm.minute),
                ),
              if (model.error case final error?)
                ListTile(
                  title: Text(error),
                  trailing: TextButton(
                    onPressed: model.refresh,
                    child: const Text('重试'),
                  ),
                ),
              ListTile(
                title: const Text('管理目标'),
                subtitle: const Text(
                  '开启个人记忆，为需要提醒的目标选择「持续跟进这个目标」。仅在本机读取，暂停、完成或删除后停止提醒。',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _manage(context),
              ),
              if (alarm != null && model.goals.isEmpty && !model.busy)
                const ListTile(title: Text('没有需要跟进的目标，暂不发送提醒')),
              for (final item in model.goals)
                ListTile(
                  title: Text(item.topic),
                  subtitle: Text(
                    '${item.studyLabel}\n${goalStep(item, model.today)}',
                  ),
                  isThreeLine: true,
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () => _manage(context, item),
                ),
            ],
          );
        },
      ),
    ),
  );
}
