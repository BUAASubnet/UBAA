import 'dart:async';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/src/features/assistant/entry.dart';

class _Goals extends Fake implements AiMemoryService, AiMemoryEvents {
  final events = StreamController<void>.broadcast();
  @override
  Stream<void> get changes => events.stream;
  int reads = 0;
  bool enabled = true;
  int progress = 40;
  bool deleted = false;
  @override
  Future<void> save({
    String? id,
    required AiMemoryKind kind,
    required String topic,
    required String text,
    AiMemoryStudy? study,
  }) async {
    expect(id, 'private-id');
    expect(study?.status, AiGoalStatus.completed);
    expect(study?.followUp, isFalse);
    progress = study!.progress!;
    events.add(null);
  }

  @override
  Future<AiMemorySnapshot> read() async {
    reads++;
    return (
      enabled: enabled,
      items: [
        if (!deleted)
          AiMemory(
            id: 'private-id',
            kind: AiMemoryKind.goal,
            topic: '私密目标',
            text: '私密正文',
            inferred: false,
            updatedAt: DateTime(2026),
            study: AiMemoryStudy(
              status: AiGoalStatus.active,
              progress: progress,
              dueDate: '2026-12-15',
              followUp: true,
            ),
          ),
      ],
    );
  }
}

class _Service extends Fake implements AiService {
  @override
  final _Goals memories = _Goals();
  @override
  Future<List<AiModelProfile>> profiles() async => [];
}

void main() {
  const channel = MethodChannel('cn.edu.buaa.ubaa/study-reminders');
  late _Service service;
  late StudyReminderStore store;
  late List<MethodCall> calls;
  late DateTime now;
  Completer<void>? scheduling;
  String? pending;
  bool allowed = true;
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  void prepare({bool system = true}) {
    service = _Service();
    calls = [];
    pending = null;
    scheduling = null;
    allowed = true;
    now = DateTime.utc(2026, 12, 13, 10, 59);
    store = StudyReminderStore(
      scope: 'test',
      values: MemoryPreferenceValues(),
      system: system,
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'schedule') await scheduling?.future;
      if (call.method == 'takeOpen') {
        final token = pending;
        pending = null;
        return token;
      }
      if (call.method == 'authorize' || call.method == 'schedule') {
        return allowed;
      }
      return null;
    });
  }

  Future<void> mount(
    WidgetTester tester, {
    String account = 'private-account',
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AssistantEntry(
          key: ValueKey(account),
          service: service,
          reminders: store.bind(account, () => true),
          child: Scaffold(body: Builder(builder: AssistantEntry.home)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> enable(WidgetTester tester) async {
    await mount(tester);
    expect(service.memories.reads, 0);
    await tester.tap(find.byTooltip('目标跟进'));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.method == 'authorize'), isEmpty);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
  }

  testWidgets('明确启用才申请权限，系统只接收时间和随机标识，变化立即撤销', (tester) async {
    prepare();
    await enable(tester);
    expect(calls.where((c) => c.method == 'authorize'), hasLength(1));
    final args =
        calls.lastWhere((c) => c.method == 'schedule').arguments as Map;
    expect(args.keys, unorderedEquals(['minute', 'token']));
    expect(args['minute'], 1140);
    expect(args.toString(), isNot(contains('private')));
    expect(args.toString(), isNot(contains('私密')));
    expect(find.text('私密目标'), findsOneWidget);
    for (final change in [
      () {
        service.memories.progress = 100;
      },
      () {
        service.memories.deleted = true;
      },
    ]) {
      calls.clear();
      change();
      service.memories.events.add(null);
      await tester.pumpAndSettle();
      expect(calls.map((c) => c.method), contains('cancel'));
      expect(find.text('私密目标'), findsNothing);
      service.memories
        ..progress = 40
        ..deleted = false
        ..enabled = true;
      service.memories.events.add(null);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(calls.last.method, 'cancel');
    expect(await store.read('private-account'), isNull);
  });
  testWidgets('同号重认证保留目标页，改由新记忆服务刷新目标', (tester) async {
    prepare();
    await enable(tester);
    final previous = service;
    service = _Service()..memories.progress = 70;
    await mount(tester);
    expect(find.text('管理目标'), findsOneWidget);
    expect(find.text('私密目标'), findsOneWidget);
    expect(previous.memories.events.hasListener, isFalse);
    expect(service.memories.events.hasListener, isTrue);
    service.memories.deleted = true;
    service.memories.events.add(null);
    await tester.pumpAndSettle();
    expect(find.text('私密目标'), findsNothing);
  });

  testWidgets('助手仍在但提醒绑定撤下时，不保留原目标页', (tester) async {
    prepare();
    await enable(tester);
    expect(find.text('管理目标'), findsOneWidget);
    await tester.pumpWidget(
      MaterialApp(
        home: AssistantEntry(
          key: const ValueKey('private-account'),
          service: service,
          child: Scaffold(body: Builder(builder: AssistantEntry.home)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('管理目标'), findsNothing);
    expect(find.byTooltip('打开 UBAA 助手'), findsOneWidget);
  });

  testWidgets('移除助手后等待在途系统排期结束再撤销，保留本机提醒偏好', (tester) async {
    prepare();
    await mount(tester);
    await tester.tap(find.byTooltip('目标跟进'));
    await tester.pumpAndSettle();
    calls.clear();
    scheduling = Completer<void>();
    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(calls.last.method, 'schedule');
    await tester.pumpWidget(const SizedBox());
    expect(calls.map((c) => c.method), isNot(contains('cancel')));
    scheduling!.complete();
    await tester.pumpAndSettle();
    expect(
      calls.map((c) => c.method),
      containsAllInOrder(['schedule', 'cancel', 'takeOpen']),
    );
    expect(await store.read('private-account'), isNotNull);
  });

  testWidgets('系统点击冷启动回到对应账号的目标，不向新账号展示', (tester) async {
    prepare();
    await enable(tester);
    final token =
        calls.lastWhere((c) => c.method == 'schedule').arguments['token']
            as String;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    pending = token;
    await mount(tester);
    expect(find.text('私密目标'), findsOneWidget);
    pending = token;
    await mount(tester, account: 'other');
    expect(find.text('私密目标'), findsNothing);
    expect(calls.map((c) => c.method), contains('cancel'));
  });
  testWidgets('系统已撤权时取消提醒，停用旧回流标识', (tester) async {
    prepare();
    await enable(tester);
    final token =
        calls.lastWhere((c) => c.method == 'schedule').arguments['token']
            as String;
    await tester.pageBack();
    await tester.pumpAndSettle();
    calls.clear();
    allowed = false;
    pending = token;
    service.memories.events.add(null);
    await tester.pumpAndSettle();
    expect(await store.read('private-account'), isNull);
    expect(calls.last.method, 'cancel');
    expect(find.text('私密目标'), findsNothing);
  });
  testWidgets('关闭记忆后清除授权，重新开启记忆不会自动恢复提醒', (tester) async {
    prepare();
    await enable(tester);
    service.memories.enabled = false;
    service.memories.events.add(null);
    await tester.pumpAndSettle();
    expect(await store.read('private-account'), isNull);
    calls.clear();
    service.memories.enabled = true;
    service.memories.events.add(null);
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.method == 'schedule'), isEmpty);
  });
  testWidgets('首页随目标进度生成今日建议，通知热启动只打开一份目标页', (tester) async {
    prepare();
    await withClock(Clock(() => now), () async {
      await enable(tester);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.textContaining('今天建议推进 20'), findsOneWidget);
      expect(find.text('私密目标'), findsNothing);
      service.memories.progress = 70;
      service.memories.events.add(null);
      await tester.pumpAndSettle();
      expect(find.textContaining('今天建议推进 10'), findsOneWidget);
      final token =
          calls.lastWhere((c) => c.method == 'schedule').arguments['token']
              as String;
      for (var i = 0; i < 2; i++) {
        pending = token;
        await messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('opened'),
          ),
          (_) {},
        );
        await tester.pumpAndSettle();
      }
      expect(find.text('私密目标'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('私密目标'), findsNothing);
    });
  });
  testWidgets('修改提醒时间只替换本机提醒，点击通知可直接完成目标', (tester) async {
    prepare();
    await enable(tester);
    final old = calls.lastWhere((c) => c.method == 'schedule').arguments as Map;
    await tester.tap(find.text('提醒时间（北京时间）'));
    await tester.pumpAndSettle();
    final picker = tester.element(find.byType(TimePickerDialog));
    Navigator.of(picker).pop(const TimeOfDay(hour: 20, minute: 15));
    await tester.pumpAndSettle();
    final updated =
        calls.lastWhere((c) => c.method == 'schedule').arguments as Map;
    expect(updated['minute'], 1215);
    expect(updated['token'], old['token']);
    expect(calls.where((c) => c.method == 'authorize'), hasLength(1));
    await tester.pageBack();
    await tester.pumpAndSettle();
    pending = updated['token'] as String;
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('opened')),
      (_) {},
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('私密目标'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).last, const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('已完成'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('已完成'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(service.memories.progress, 100);
    expect(calls.last.method, 'cancel');
    expect(find.text('私密目标'), findsNothing);
  });
  testWidgets('拒绝权限不会保存启用或注册通知', (tester) async {
    prepare();
    allowed = false;
    await enable(tester);
    expect(await store.read('private-account'), isNull);
    expect(calls.where((c) => c.method == 'schedule'), isEmpty);
    expect(find.textContaining('系统通知权限'), findsOneWidget);
  });
  testWidgets('非系统平台按北京时间跨日更新计划，每天到点一次且可打开目标', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    prepare(system: false);
    await withClock(Clock(() => now), () async {
      await enable(tester);
      expect(find.textContaining('20 个百分点'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      now = now.add(const Duration(minutes: 1));
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(find.text('查看目标'), findsOneWidget);
      await tester.tap(find.text('查看目标'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      service.memories.events.add(null);
      await tester.pumpAndSettle();
      expect(find.text('查看目标'), findsNothing);
      now = now.add(const Duration(days: 1));
      await tester.pump(const Duration(days: 1));
      await tester.pumpAndSettle();
      expect(find.text('查看目标'), findsOneWidget);
      await tester.tap(find.text('查看目标'));
      await tester.pumpAndSettle();
      expect(find.textContaining('30 个百分点'), findsOneWidget);
      expect(calls, isEmpty);
    });
  });
}
