import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BridgeAgendaKind,
        BridgeAgendaStore,
        BridgeAgendaDraft,
        BridgeAgendaTime,
        BridgeAgendaContent;
import 'package:ubaa_domain/ubaa_domain.dart';

import '../support/real_stack_app.dart';
import '../support/sim_campus_state.dart';
import 'driver.dart';
import 'task_cases.dart';
import 'task_ui.dart';

part 'task_checks.dart';
part 'task_holdout.dart';
part 'task_lifecycle.dart';

void main() {
  final scenario = TaskCase(Platform.environment['UBAA_TASK_CASE']!);
  testWidgets('校园助手真实 FRB：${scenario.name}', (tester) async {
    final driver = ChatDriver(tester);
    final campus = scenario.campus;
    await driver.startHost(
      prepareSchool: (school) => school.task = campus,
      gateway: scenario.vpn ? 'off_campus' : 'campus',
    );
    final service = driver.assistant;
    final profile = (await tester.runAsync(() async {
      final port = int.parse(Platform.environment['UBAA_SCENARIO_PORT']!);
      await service.save(
        AiModelProfile(
          id: '',
          name: '离线助手',
          baseUrl: 'http://127.0.0.1:$port',
          model: 'demo',
          permissions: scenario.permissions,
        ),
        Platform.environment['UBAA_SCENARIO_TOKEN']!,
      );
      return (await service.profiles()).single;
    }))!;
    expect(profile.automaticRenewal, isFalse);
    scenario.script(driver.school.day(1));
    if (scenario.compareRooms) await _occupy(driver, scenario.name);
    final before = await driver.agenda();
    if (!scenario.compareRooms) expect(before, isEmpty);
    campus.calls.clear();
    campus.loanList = null;
    if (scenario.name.endsWith('-ui')) {
      await TaskChat(driver, scenario, campus).run();
      return;
    }
    final run = _Turn(driver, scenario, campus);
    if (scenario.name.endsWith('-stop')) {
      await run.stopInFlight(profile);
      return;
    }
    await run.start(profile);
    if (scenario.name == 'renew-switch') {
      await run.switchAccount();
      return;
    }
    await run.interact(profile);
    await run.finish();
    final after = await driver.agenda();
    if (scenario.name == 'book') {
      final item = after.single.content;
      expect(item.kind, BridgeAgendaKind.task);
      expect(item.title, '准备讨论材料');
      expect(item.allDay, isFalse);
      run.at(item.due!.rfc3339, '13:40');
    } else {
      expect(after, before);
    }
    run.check();
  }, timeout: const Timeout(Duration(minutes: 2)));
}

/// 监听正式账号服务。回调只收集事件，由测试在等待边界核实请求和数据库后再响应。
final class _Turn {
  _Turn(this.d, this.scenario, this.campus);
  final ChatDriver d;
  final TaskCase scenario;
  final SimTaskCampus campus;
  final events = <AiTaskEvent>[];
  final localCards = <AiToolCard>[];
  final errors = <Type>[];
  late final StreamSubscription<String> subscription;
  bool done = false;
  int forms = 0;
  String get tomorrow => d.school.day(1);
  List<AiTaskConfirmation> get approvals =>
      events.whereType<AiTaskConfirmation>().toList();
  AiTaskDelivery get delivery => events.whereType<AiTaskDelivery>().last;
  Map<int, AiTaskReceipt> get receipts => {
    for (final receipt in events.whereType<AiTaskReceipt>())
      receipt.index: receipt,
  };

  Future<void> start(AiModelProfile profile) async {
    final tools = AiTurnTools(
      readOnly: scenario.readOnly,
      feedback: AiTurnFeedback(onTask: events.add),
      onCard: localCards.add,
      onBusiness: scenario.readOnly
          ? null
          : () => AiBusinessInteraction(
              choose: (_) async => fail('任务不应调用独立办理的选择器'),
              confirm: (_, _) async => fail('任务不应调用独立办理的确认框'),
              venue: form,
            ),
      agenda: !scenario.booking
          ? null
          : AiAgendaTurn(
              session: Object(),
              number: 1,
              confirm: (_, _) async => fail('应由本轮待办确认卡收集决定'),
              onReceipt: (_, _) => fail('任务回执不能通过原日程通道交付'),
            ),
    );
    await d.tester.runAsync(() async {
      subscription = d.assistant
          .chat(scenario.question, expectedProfile: profile, tools: tools)
          .listen(
            (_) {},
            onError: (Object e) => errors.add(e.runtimeType),
            onDone: () => done = true,
          );
    });
    addTearDown(() => d.tester.runAsync(subscription.cancel));
  }

  Future<CgyySubmitInput> form(AiVenueForm request) async {
    forms++;
    expect(approvals.single.kind, AiTaskAction.reserve);
    expect(d.stack.server.roomSubmitCount, 0);
    expect(request.route, ConnectionMode.direct);
    final slot = request.actions.single;
    expect((
      slot.venueSiteId,
      slot.spaceId,
      slot.timeId,
      slot.reservationDate,
    ), scenario.compareRooms ? (4, 52, 52, tomorrow) : (4, 6, 242, tomorrow));
    final purposes = await request.purposes(true);
    final purpose = purposes.details
        .map((r) => r.presentation)
        .whereType<CgyyPurposePresentation>()
        .single;
    expect(purpose.isStaticFallback, isFalse);
    return CgyySubmitInput(
      actions: request.actions,
      phone: '010-00000000',
      theme: '图论研讨',
      purposeType: purpose.key,
      joinerNum: 1,
      activityContent: '讨论课堂练习',
      joiners: '合成同学',
      isPhilosophySocialSciences: false,
      isOffSchoolJoiner: false,
    );
  }

  Future<void> until(bool Function() ready) => pumpUntilReal(
    d.tester,
    () => done || errors.isNotEmpty || ready(),
    reason: '未到达预期交互或终态',
    debugInfo: () => events.map((e) => e.runtimeType).join('、'),
  );

  Future<void> interact(AiModelProfile profile) async {
    if (scenario.readOnly) {
      await until(() => events.whereType<AiTaskPermission>().isNotEmpty);
      final ask = events.whereType<AiTaskPermission>().single;
      expect(ask.category, AiDataCategory.loans);
      expect(endpoints, isNot(contains(TaskEndpoint.loans)));
      ask.respond(AiTaskPermissionChoice.once);
      return;
    }
    if (scenario.name == 'c4') {
      await until(() => events.whereType<AiTaskSelection>().isNotEmpty);
      final choice = events.whereType<AiTaskSelection>().single;
      expect(choice.choices, unorderedEquals(['v1', 'v2']));
      expect(done, isFalse);
      expect(approvals, isEmpty);
      expect(d.stack.server.roomSubmitCount, 0);
      choice.respond(null);
      choice.respond('v1');
      return;
    }
    if (scenario.vpn || scenario.name == 'c1' || scenario.name == 'c3') return;
    await until(() => approvals.isNotEmpty);
    expect(errors, isEmpty);
    expect(done, isFalse);
    final first = approvals.single;
    expect(
      first.kind,
      scenario.booking ? AiTaskAction.reserve : AiTaskAction.renew,
    );
    expect(first.reference, scenario.target);
    expect(d.stack.server.roomSubmitCount, 0);
    expect(d.stack.server.renewAttempts, 0);
    expect(forms, 0);
    if (scenario.name == 'renew-revoke') {
      await d.tester.runAsync(
        () => d.assistant.save(
          profile.copyWith(
            permissions: AiProfilePermissions(
              categories: [AiDataCategory.calendar],
            ),
          ),
          null,
        ),
      );
      first.respond(true);
      return;
    }
    campus.challengeAfterRenewal = scenario.name == 'renew-reauth';
    first.respond(scenario.name != 'renew-cancel');
    // 迟到的同一回调不得改变拒绝决定，也不能领到第二次提交许可。
    first.respond(true);
    if (scenario.name == 'renew-reauth') await reauthenticate();
    if (scenario.name != 'book' && scenario.name != 'book-cancel') return;
    await until(() => approvals.length == 2);
    expect(errors, isEmpty);
    expect(approvals, hasLength(2));
    expect(receipts[0]?.status, AiTaskWriteStatus.verified);
    expect(
      events.indexOf(receipts[0]!),
      lessThan(events.indexOf(approvals.last)),
    );
    expect(await d.agenda(), isEmpty);
    final second = approvals.last;
    expect(second.kind, AiTaskAction.todo);
    expect(second.content!.title, '准备讨论材料');
    at(second.content!.due!.rfc3339, '13:40');
    second.respond(scenario.name == 'book');
    second.respond(true);
  }

  Future<void> finish() async {
    await pumpUntilReal(d.tester, () => done, reason: '分段交互后聊天订阅未关闭');
    if (scenario.readOnly || scenario.name == 'renew-revoke') {
      final profile = (await d.tester.runAsync(d.assistant.profiles))!.single;
      expect(profile.allows(AiDataCategory.loans), isFalse);
    }
    if (scenario.name == 'renew-revoke') {
      expect(errors, everyElement(AiException));
      scenario.checkRelay(null);
      return;
    }
    expect(errors, isEmpty);
    final end = events.whereType<AiTaskFinished>().single;
    expect(events.last, same(end));
    expect(end.error, isNull);
    expect(end.stop, switch (scenario.name) {
      'renew-cancel' || 'book-cancel' => AiTaskStop.cancelled,
      'c3' => AiTaskStop.noMatch,
      'c4' => AiTaskStop.cancelled,
      'renew-vpn' => AiTaskStop.unsupported,
      'book-no-id' => AiTaskStop.unknown,
      'book-pending' => AiTaskStop.pending,
      _ => AiTaskStop.finished,
    });
    scenario.checkRelay(events.whereType<AiTaskUsage>().single);
  }
}
