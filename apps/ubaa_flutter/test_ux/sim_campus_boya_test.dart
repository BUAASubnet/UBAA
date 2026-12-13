import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart' show AccountAssistant;
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

import '../tool/campus_sim/media.dart';
import 'support/real_stack_app.dart';
import 'support/sim_campus_client.dart';
import 'support/sim_campus_server.dart';
import 'support/sim_campus_state.dart' show SimStudent;

Future<FeatureDetail> _chosen(BridgeSessionClient client) async {
  final page = await client.fetchCoreSlot(
    CoreSlotId.bykcChosen,
    forceRefresh: true,
  ) as FeatureResult;
  return page.details.singleWhere(
    (row) => row.presentation is BykcChosenPresentation,
  );
}

BykcSignAction _action(FeatureDetail row, BykcSignKind kind) =>
    row.actions.whereType<BykcSignAction>().singleWhere((a) => a.kind == kind);

Future<int?> _checkin(BridgeSessionClient client) async =>
    ((await _chosen(client)).presentation as BykcChosenPresentation).checkin;

BridgeAiBusinessDecision _decision(BridgeAiBusiness op) =>
    BridgeAiBusinessDecision(
      allowChoice: false,
      preferred: const [],
      plan: BridgeAiBusinessPlan(
        operation: op,
        terms: const [],
        exclude: const [],
      ),
    );

void main() {
  test('模拟校园不提供定位权限或坐标', () {
    final media = campusSimMedia(
      videoPlayback: const UnavailableVideoPlayback(),
    );
    expect(media.locationProvider, isNull);
    expect(media.permissionGateway, isNull);
  });
  for (final fullAccess in [false, true]) {
    test(
      '无签到点：${fullAccess ? '全部权限' : '逐条确认'}下不交互、不提交上下课',
      () => _attendance(withPoints: false, fullAccess: fullAccess),
    );
  }
  test('有签到点：拒绝、成功和回执丢失均不重放', () => _attendance(withPoints: true));
  test('仅匹配有效签到请求，服务端拒绝重复提交', _strictWrites);
  test('学生间隔离，合成点位不需设备坐标，重启保留，重置清除', _persistence);
}

Future<void> _attendance({
  required bool withPoints,
  bool fullAccess = false,
}) async {
  final stack = await RealStackTestEnv.create();
  addTearDown(stack.dispose);
  final server = stack.server;
  server.useSchool(Directory('${stack.configDir.path}/school'));
  final session = await login(
    stack,
    withPoints ? 'fixture-peer' : 'fixture-user',
  );
  final client = session.store.activeBridgeClient!;
  expect((await client.bykcSelectCourse(42)).success, isTrue);
  final row = await _chosen(client);
  for (final kind in [BykcSignKind.signIn, BykcSignKind.signOut]) {
    final action = _action(row, kind);
    expect(action.eligibility, ActionEligibility.allowed);
    expect(action.requiresCoordinates, !withPoints);
    expect(action.canSubmit, withPoints);
  }
  final phases = <AiPhase>[];
  var prompts = 0;
  await session.setAssistantEnabled(true);
  final business = (session.assistant! as AccountAssistant).business!;
  // 从正式会话的已核实办理入口开始，替代界面选择，不创建模型或调用定位插件。
  Future<String> run(
    BridgeAiBusinessDecision task, {
    bool confirm = true,
    bool? autonomous,
  }) {
    phases.clear();
    return business.runVerified(
      task,
      AiBusinessInteraction(
        choose: (_) async {
          prompts++;
          return null;
        },
        confirm: (_, _) async {
          prompts++;
          return confirm;
        },
      ),
      prompt: task.plan.operation == BridgeAiBusiness.bykcSignIn
          ? '请帮我博雅上课'
          : '请帮我博雅下课',
      fullAccess: autonomous ?? fullAccess,
      current: () async => session.store.activeBridgeClient == client,
      onPhase: phases.add,
    );
  }

  if (!withPoints) {
    for (final op in [
      BridgeAiBusiness.bykcSignIn,
      BridgeAiBusiness.bykcSignOut,
    ]) {
      final task = _decision(op);
      final receipt = await run(task);
      expect(
        receipt,
        contains(op == BridgeAiBusiness.bykcSignIn ? '博雅上课' : '博雅下课'),
      );
      expect(receipt, contains('未提交'));
      expect(phases, [AiPhase.skipped]);
      await run(task);
      expect(phases, [AiPhase.skipped]);
      expect(prompts, 0);
      expect(server.boyaSignAttempts, 0);
      expect(await _checkin(client), 0);
    }
    return;
  }

  final rejected = _decision(BridgeAiBusiness.bykcSignIn);
  await run(rejected, confirm: false);
  expect(phases, [AiPhase.confirmation, AiPhase.declined]);
  await run(rejected);
  expect(phases, [AiPhase.skipped]);
  expect(server.boyaSignAttempts, 0);
  expect(await _checkin(client), 0);

  final enter = _decision(BridgeAiBusiness.bykcSignIn);
  expect(await run(enter), contains('ok'));
  expect(phases, [AiPhase.confirmation, AiPhase.submitting, AiPhase.applied]);
  expect(await _checkin(client), 5);
  await run(enter);
  expect(phases, [AiPhase.skipped]);
  expect(server.boyaSignAttempts, 1);
  final signed = _action(await _chosen(client), BykcSignKind.signIn);
  expect(signed.eligibility, ActionEligibility.denied);
  expect(signed.canSubmit, isFalse);

  final exit = _decision(BridgeAiBusiness.bykcSignOut);
  server.fault = SimFault.unknown;
  final receipt = await run(exit, autonomous: true);
  expect(phases, [AiPhase.submitting, AiPhase.unknown]);
  expect(receipt, contains('最新状态'));
  await run(exit);
  expect(phases, [AiPhase.skipped]);
  server.fault = SimFault.none;
  expect(await _checkin(client), 1);
  expect(server.boyaSignAttempts, 2);
  expect(prompts, 2);
  expect(server.requests, isEmpty);
}

Future<void> _persistence() async {
  final dir = await Directory.systemTemp.createTemp('boya-');
  addTearDown(() => dir.delete(recursive: true));
  final server = await openSchool(dir);
  final a = await student(server);
  final b = await student(server, 'fixture-peer');
  for (final client in [a, b]) {
    expect((await client.bykcSelectCourse(42)).success, isTrue);
  }
  final action = _action(await _chosen(b), BykcSignKind.signIn);
  expect(action.eligibility, ActionEligibility.allowed);
  expect(action.requiresCoordinates, isFalse);
  Future<ActionResult> sign() =>
      b.bykcSignCourse(courseId: 42, kind: BykcSignKind.signIn);
  expect((await sign()).success, isTrue);
  expect(await _checkin(a), 0);
  expect(await _checkin(b), 5);
  await expectLater(sign(), throwsA(isA<BackendException>()));
  expect(server.boyaSignAttempts, 1);
  expect(
    (await b.bykcSignCourse(courseId: 42, kind: BykcSignKind.signOut)).success,
    isTrue,
  );
  expect(server.boyaSignAttempts, 2);
  expect(await _checkin(b), 1);
  final page = await read(
    b,
    const BykcCourseDetailKey(courseId: 42, full: true),
  );
  final detail =
      (page.details.single.presentation as BykcCoursePresentation).supplement!;
  expect(detail.signConfig?.signPointCount, 1);
  expect(detail.attendance?.recordId, 9);
  expect(detail.attendance?.courseId, 42);
  expect(detail.attendance?.checkin, 1);
  final state =
      jsonDecode(await File('${dir.path}/school.json').readAsString()) as Map;
  expect(
    (state['TEST-0002'] as Map).keys,
    unorderedEquals(['enrolled', 'checkin']),
  );
  await server.close();
  final restored = await openSchool(dir);
  final same = await student(restored, 'fixture-peer');
  expect(await _checkin(same), 1);
  restored.reset();
  expect((await same.bykcSelectCourse(42)).success, isTrue);
  expect(await _checkin(same), 0);
  expect(
    (await same.bykcSignCourse(
      courseId: 42,
      kind: BykcSignKind.signOut,
    )).success,
    isTrue,
  );
  expect(await _checkin(same), 7);
}

Future<void> _strictWrites() async {
  final server = await openSchool();
  const peer = SimStudent.second;
  final client = await student(server, peer.username);
  final loopback = HttpClient()..findProxy = (_) => 'DIRECT';
  addTearDown(loopback.close);
  Future<Object> send(Map<String, Object> form, {String kind = 'write'}) async {
    final request = await loopback.postUrl(
      Uri.parse('${server.baseUrl}/__ubaa_sim/http'),
    );
    request.write(
      jsonEncode({
        'url': 'https://bykc.buaa.edu.cn/sscv/signCourseByUser',
        'method': 'POST',
        'kind': kind,
        'headers': {'Cookie': 'CASTGC=${peer.tag}'},
        'body_base64': base64Encode(utf8.encode(jsonEncode(form))),
      }),
    );
    final reply = jsonDecode(
      await utf8.decoder.bind(await request.close()).join(),
    );
    if (reply['status'] != 200) return reply['status'];
    return jsonDecode(
      utf8.decode(base64Decode(reply['body_base64'])),
    )['status'];
  }

  const form = {'courseId': 42, 'signType': 1, 'signLat': 1.0, 'signLng': 2.0};
  expect(await send(form), '1');
  expect((await client.bykcSelectCourse(42)).success, isTrue);
  expect(await send(form, kind: 'execute'), 404);
  for (final invalid in [
    {...form, 'courseId': 9},
    {...form, 'signType': 3},
    {...form, 'signLat': 91.0},
    {...form}..remove('signLng'),
    {...form, 'extra': 0},
  ]) {
    expect(await send(invalid), 404);
  }
  expect(await _checkin(client), 0);
  server.fault = SimFault.business;
  expect(await send(form), '1');
  server.fault = SimFault.none;
  expect(await _checkin(client), 0);
  expect(await send(form), '0');
  expect(await send(form), '1');
  expect(await _checkin(client), 5);
  expect(server.requests, isEmpty);
}
