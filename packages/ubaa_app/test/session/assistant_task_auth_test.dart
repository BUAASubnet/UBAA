import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/session/account_lifecycle.dart';
import 'package:ubaa_app/src/session/session_auth_coordinator.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/recovery.dart';

import '../services/assistant_storage_fakes.dart';
import '../services/assistant_task_fixture.dart';
import '../services/business_fixture.dart' show LoanWrites;
import 'captcha_fake_client.dart';

SessionAuthCoordinator _auth(
  AccountSessionScope scope,
  SecureLocalAccountStore accounts,
) => SessionAuthCoordinator(
  diagnostics: scope.store.diagnostics,
  signals: (
    phase: ValueNotifier(AppPhase.home),
    error: ValueNotifier<UiError?>(null),
    needsInteraction: ValueNotifier<String?>(null),
    user: ValueNotifier<UserSummary?>(null),
  ),
  isDisposed: () => scope.isDisposed,
  activeScope: () => scope,
  requireActiveClient: () => scope.client,
  loginClient: () => null,
  setLoginClient: (_) => fail('不应替换业务客户端'),
  openClient: () => fail('不应打开新客户端'),
  setAutoLoginEnabled: (_) {},
  teardownActiveScope: () => fail('不应销毁账号作用域'),
  activateOpenedScope:
      ({
        required account,
        required client,
        required snapshot,
        required triggerStartupRevalidation,
        initialProfile,
        sharedSnapshot,
      }) => fail('不应切换登录账号'),
  lifecycle: (_) => AccountLifecycle(
    directory: '/fixture',
    store: accounts,
    vault: null,
    useNativeAgenda: false,
  ),
  localAccountStore: accounts,
  appService: null,
  revalidateStaleVisible: () async {},
);

void main() {
  for (final outcome in ['成功', '取消', '失败', '身份不符', '业务会话变更', '原任务取消']) {
    test('本轮原位认证经验证码返回：$outcome', () async {
      final accounts = await savedAccounts() as SecureLocalAccountStore;
      final snapshot = (await accounts.capture())!;
      final account = snapshot.state.account!;
      final client = CaptchaFakeClient(accountId: account.id);
      final store = ResourceStore()
        ..attachClient(client, accountId: account.id);
      addTearDown(store.dispose);
      final turn = FakeTaskTurn()
        ..segments.addAll([
          [taskNeed(BridgeTaskNeedKind.permission, 1)],
          [taskNeed(BridgeTaskNeedKind.authentication, 2)],
          [taskFinished],
        ]);
      final next = FakeTaskTurn()
        ..segments.addAll([
          [taskNeed(BridgeTaskNeedKind.permission, 3)],
          [taskCards, taskFinished],
        ]);
      final opened = <int>[];
      final writes = LoanWrites();
      final scope = AccountSessionScope(
        generation: 1,
        account: account,
        client: client,
        store: store,
        sharedSnapshot: snapshot,
        accounts: accounts,
        createAssistant: (profiles) => AccountAssistant(
          profiles,
          configDir: '/fixture',
          resources: store,
          business: AssistantBusiness(
            client,
            writes,
            ihome: () => null,
            report: (_) => fail('不应提交'),
          ),
          temporary: FakeAiPage.new,
          checkInput: ({required text}) => false,
          open:
              ({
                required binding,
                required baseUrl,
                required model,
                required apiKey,
                required options,
              }) async {
                opened.add(binding.generation);
                expect(options.dialect, BridgeAiDialect.deepSeek);
                expect(options.nonStreaming, isTrue);
                return opened.length == 1 ? turn : next;
              },
        ),
      );
      addTearDown(scope.dispose);
      final auth = _auth(scope, accounts);
      addTearDown(auth.dispose);
      await scope.setAssistantEnabled(true);
      final assistant = scope.assistant!;
      await assistant.save(
        const AiModelProfile(
          id: '',
          name: '合成服务',
          baseUrl: 'https://example.invalid',
          model: 'demo',
          dialect: AiDialect.deepSeek,
          fullAccess: true,
          probe: (
            streaming: false,
            tools: true,
            nonStreaming: true,
            structuredOutput: null,
          ),
        ),
        'fixture-key',
      );
      final pending = Completer<AiTaskAuthentication>();
      var permissions = 0;
      final response = assistant
          .chat(
            '合成查询',
            expectedProfile: (await assistant.profiles()).single,
            tools: AiTurnTools(
              onCard: (_) => fail('不能转入旧链路'),
              onBusiness: () => fail('不应打开表单'),
              feedback: AiTurnFeedback(
                onTask: (event) {
                  if (event is AiTaskAuthentication) pending.complete(event);
                  if (event is AiTaskPermission) {
                    permissions++;
                    event.respond(AiTaskPermissionChoice.always);
                  }
                },
              ),
            ),
          )
          .toList();
      final request = await pending.future;
      await auth.reauthenticateInPlace(
        LoginInput(username: account.username, password: 'fixture-password'),
        task: request,
      );
      expect(auth.verification.value, isNotNull);
      expect(turn.tickets, [1]);
      if (outcome == '取消') {
        auth.cancelLoginCaptcha();
      } else {
        if (outcome == '失败') client.failComplete = true;
        if (outcome == '身份不符') client.profileUsername = 'fixture-other';
        if (outcome == '业务会话变更') store.clearBusinessSlots();
        if (outcome == '原任务取消') {
          request.cancel();
          await response;
        }
        auth.setLoginCaptchaAnswer(ConnectionMode.direct, '1234');
        final submit = auth.submitLoginCaptcha();
        if (outcome == '失败' || outcome == '身份不符') {
          await expectLater(submit, throwsA(isA<BackendException>()));
        } else {
          await submit;
        }
      }
      if (outcome == '原任务取消') expect(client.submitCalls, 0);
      expect(auth.verification.value, isNull);
      expect(await response, isEmpty);
      expect(permissions, 1);
      expect(writes.sent, isEmpty);
      expect(next.entries, isEmpty);
      if (outcome == '成功') {
        final current = (await accounts.capture())!;
        expect(
          current.state.generation,
          greaterThan(snapshot.state.generation),
        );
        expect(request.continuesWith(scope.assistant!), isTrue);
        expect(opened, [snapshot.state.generation, current.state.generation]);
        expect(client.ticketBindings.single.$1, account.username);
        expect(
          scope.assistant!.business!.client,
          same(store.activeBridgeClient),
        );
        expect(next.previous, same(turn));
        expect(next.tickets, [2, 3]);
        expect(next.repliesSent.single.accepted, isTrue);
        expect(
          next.accessLog.every((a) => !a.automatic && a.categories.isEmpty),
          isTrue,
        );
        expect(
          (await scope.assistant!.profiles()).single.allows(
            AiDataCategory.loans,
          ),
          isTrue,
        );
      } else {
        expect(next.previous, isNull);
        expect(next.tickets, isEmpty);
        if (outcome != '业务会话变更') {
          expect(turn.repliesSent.last.accepted, isFalse);
          expect(scope.assistant, same(assistant));
        }
      }
    });
  }
}
