import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/session/account_lifecycle.dart';
import 'package:ubaa_app/src/session/login_context.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/recovery.dart';

import '../services/assistant_storage_fakes.dart';
import '../services/assistant_task_fixture.dart';
import '../services/business_fixture.dart' show LoanWrites;
import 'captcha_fake_client.dart';

LoginContext _auth(
  AuthenticatedSession scope,
  MobileAccountStateStore accounts,
) => LoginContext(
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
  openClient: () => fail('不应打开新客户端'),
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
      final accounts = await savedAccounts() as MobileAccountStateStore;
      final snapshot = (await accounts.capture())!;
      final account = snapshot.state.account!;
      final client = CaptchaFakeClient(accountId: account.id);
      final store = ResourceStore(client: client, accountId: account.id);
      addTearDown(store.dispose);
      final turn = AuthSession()..need(BridgeAgentNeedKind.reauth, 1);
      final opened = <int>[];
      final histories = <FakeAiHistory>[];
      final memoryGenerations = <int>[];
      final writes = LoanWrites();
      final scope = AuthenticatedSession(
        accountKey: 'fixture',
        offline: ValueNotifier(false),
        account: account,
        client: client,
        store: store,
        sharedSnapshot: snapshot,
        accounts: accounts,
        createAssistant: (profiles) => AccountAssistant(
          profiles,
          configDir: '/fixture',
          resources: store,
          business: AssistantBusiness(client, writes),
          capture: (binding) async {
            opened.add(binding.generation);
            return FakeAccount();
          },
          openHistory: ({required configDir, required accountId}) async {
            final history = FakeAiHistory();
            histories.add(history);
            return history;
          },
          openMemories: ({required history, required binding}) async {
            memoryGenerations.add(binding.generation);
            return FakeAiMemories();
          },
          openAgent: (scope, config, history, handles) async {
            expect(config.options!.dialect, BridgeAiDialect.deepSeek);
            expect(config.options!.nonStreaming, isTrue);
            return turn;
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
          consentConfirmed: true,
          id: '',
          name: '合成服务',
          baseUrl: 'https://example.invalid',
          model: 'demo',
          dialect: AiDialect.deepSeek,
          probe: (
            vision: AiSupport.unknown,
            reasoning: AiSupport.unknown,
            streaming: AiSupport.unknown,
            tools: AiSupport.supported,
            nonStreaming: true,
          ),
        ),
        'fixture-key',
      );
      final pending = Completer<AiTaskAuthentication>();
      final response = assistant
          .chat(
            '合成查询',
            conversationId: '对话',
            expectedProfile: (await assistant.profiles()).single,
            tools: AiTurnTools(
              onCard: (_) => fail('不能转入旧链路'),
              onBusiness: () => fail('不应打开表单'),
              onTask: (event) {
                if (event is AiTaskAuthentication) pending.complete(event);
              },
            ),
          )
          .toList();
      final request = await pending.future;
      await auth.reauthenticateInPlace(
        LoginInput(username: account.username, password: 'fixture-password'),
        task: request,
      );
      expect(auth.verification.value, isNotNull);
      expect(turn.tickets, isEmpty);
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
      expect(writes.sent, isEmpty);

      if (outcome == '成功') {
        final current = (await accounts.capture())!;
        expect(
          current.state.generation,
          greaterThan(snapshot.state.generation),
        );
        expect(request.continuesWith(scope.assistant!), isTrue);
        expect(opened, [snapshot.state.generation, current.state.generation]);
        expect(memoryGenerations, opened);
        expect(histories, hasLength(2));
        expect(histories.first.lastPage.released, isTrue);
        expect(histories.last.lastPage.savedPrompt, '合成查询');
        expect(client.ticketBindings.single.$1, account.username);
        expect(
          scope.assistant!.business!.client,
          same(store.activeBridgeClient),
        );
        expect(turn.generation, BigInt.from(current.state.generation));
        expect(turn.tickets, [1]);
      } else {
        expect(turn.generation, isNull);
      }
    });
  }
}
