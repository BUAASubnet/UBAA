import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/recovery.dart' as offline;
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('签到二维码状态查询共用正在进行的强刷且保持静默', () async {
    final pause = AsyncPause();
    final client = FakeBridgeSessionClient()
      ..corePauseFor = ((id) => id == CoreSlotId.signinToday ? pause : null);
    final session = AppSession(
      configDir: '/tmp/ubaa-signin-poll',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    session.store.signinToday.seed(
      const ReadResult<List<SigninClass>>(data: <SigninClass>[]),
      updatedAt: DateTime.now(),
    );
    final first = session.current.checkSigninSigned('fixture-course');
    await pause.reached;
    final second = session.current.checkSigninSigned('fixture-course');
    expect(
      session.store.signinToday.value.activity,
      SyncActivity.silentRevalidating,
    );
    expect(
      client.fetchedCoreSlots.where((id) => id == CoreSlotId.signinToday),
      hasLength(1),
    );
    pause.release();
    expect(await Future.wait([first, second]), [false, false]);
  });

  test(
    '冷启动携带 BootstrapSnapshot 在切入 AppPhase.home 前同步灌入首页槽位（0 帧骨架屏）并仅触发 1 次静默重验',
    () async {
      final pause = AsyncPause();
      final client = FakeBridgeSessionClient(accountId: '2020001');
      client.corePauseFor = (id) =>
          id == CoreSlotId.scheduleToday ? pause : null;
      client.remoteCoreData[CoreSlotId.scheduleToday] =
          const ReadResult<BridgeTodaySchedule>(
            data: BridgeTodaySchedule(
              date: '2026-09-21',
              classes: <TodayClass>[TodayClass(bizName: '数字逻辑')],
            ),
          );

      final adapter = FakeBridgeAdapter(
        accountClientFactory: (_, _) => client,
        bootstrapByAccount: <String, BootstrapData>{
          '2020001': sampleBootstrapData(
            accountId: '2020001',
            todayClasses: const <TodayClass>[TodayClass(bizName: '缓存高数')],
            homeTodos: <HomeTodo>[
              HomeTodo(
                id: 'todo-1',
                feature: FeatureId.spoc,
                title: '实验报告',
                subtitle: 'SPOC',
                statusLabel: '待提交',
                timeLabel: '明天 12:00',
                sortTime: DateTime.utc(2026, 9, 22),
                navigation: const OpenFeatureRootTarget(
                  feature: FeatureId.spoc,
                ),
              ),
            ],
          ),
        },
      );

      final accounts = MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'id-2020001',
          username: '2020001',
        ),
      );
      final session = AppSession(
        configDir: '/tmp/ubaa-startup',
        bridge: adapter,
        localAccountStore: accounts,
      );
      addTearDown(session.dispose);

      final observedOnHomeFlip =
          <({bool hasSchedule, bool hasTodos, bool showsSpinner})>[];
      session.phase.addListener(() {
        if (session.phase.value == AppPhase.home) {
          observedOnHomeFlip.add((
            hasSchedule: session.store.scheduleToday.value.hasData,
            hasTodos: session.store.homeTodos.value.hasData,
            showsSpinner: session.store.scheduleToday.value.showsSpinner,
          ));
        }
      });

      await session.bootstrap();
      expect(session.phase.value, AppPhase.home);
      expect(observedOnHomeFlip, [
        (hasSchedule: true, hasTodos: true, showsSpinner: false),
      ]);
      expect(
        session.store.scheduleToday.value.data?.data.classes.single.bizName,
        '缓存高数',
      );
      expect(session.user.value?.username, '2020001');

      // 启动静默重验只触发 1 次且不显示转圈
      await pause.reached;
      expect(
        session.store.scheduleToday.value.activity,
        SyncActivity.silentRevalidating,
      );
      expect(session.store.scheduleToday.value.showsSpinner, isFalse);
      pause.release();
      await Future<void>.delayed(Duration.zero);

      expect(
        client.fetchedCoreSlots
            .where((id) => id == CoreSlotId.scheduleToday)
            .length,
        1,
      );
      expect(
        session.store.scheduleToday.value.data?.data.classes.single.bizName,
        '数字逻辑',
      );
    },
  );

  test('SecureMaterialStore 锁定或密钥缺失时安全回退登录页而非崩溃', () async {
    final accounts =
        MemoryLocalAccountStore(
            initialAccount: const LocalAccount(id: 'id-1', username: 'user1'),
          )
          ..cacheKeyError = const CredentialVaultException(
            CredentialVaultErrorCode.unavailable,
          );
    final adapter = FakeBridgeAdapter();
    final session = AppSession(
      configDir: '/tmp/ubaa-locked',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap();
    expect(session.phase.value, AppPhase.login);
    expect(adapter.openedPreAuthClients, hasLength(1));
    expect(adapter.accountClients, isEmpty);
  });

  test('openAccount 异常（库损坏/身份不匹配）安全回退登录页并释放资源', () async {
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-1', username: 'user1'),
    );
    final adapter = FakeBridgeAdapter()
      ..openAccountError = const BackendException(UbaaErrorCode.internalError);
    final session = AppSession(
      configDir: '/tmp/ubaa-corrupt',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap();
    expect(session.phase.value, AppPhase.login);
    expect(adapter.openedPreAuthClients, hasLength(1));
  });

  test('交互式登录保留本地账号并按 rememberPassword 保存凭据且预填快照进入主页', () async {
    final accounts = MemoryLocalAccountStore();
    final vault = MemoryCredentialVault();
    final preAuthClient = FakeBridgeSessionClient(accountId: '2020999');
    final adapter = FakeBridgeAdapter(openClientFactory: () => preAuthClient);

    final session = AppSession(
      configDir: '/tmp/ubaa-login',
      bridge: adapter,
      localAccountStore: accounts,
      credentialVault: vault,
    );
    addTearDown(session.dispose);

    await session.bootstrap();
    expect(session.phase.value, AppPhase.login);

    await session.login(
      const LoginInput(
        username: '2020999',
        password: 'secret',
        rememberPassword: true,
        autoLogin: true,
      ),
      triggerStartupRevalidation: false,
    );

    expect(session.phase.value, AppPhase.home);
    expect(session.user.value?.username, '2020999');
    expect((await accounts.read())?.account?.username, '2020999');
    final saved = await vault.read();
    expect(saved?.username, '2020999');
    expect(saved?.autoLogin, isTrue);
    expect(session.store.scheduleToday.value.hasData, isTrue);
  });

  test('取消记住密码后冷启动进入登录页', () async {
    final accounts = MemoryLocalAccountStore();
    final adapter = FakeBridgeAdapter();
    AppSession open() => AppSession(
      configDir: '/tmp/ubaa-session-only',
      bridge: adapter,
      localAccountStore: accounts,
    );
    final session = open();
    addTearDown(session.dispose);
    await session.bootstrap();
    await session.login(
      const LoginInput(username: 'fixture-user', password: 'secret'),
      triggerStartupRevalidation: false,
    );
    expect(session.phase.value, AppPhase.home);
    expect((await accounts.read())?.canRestore, isFalse);
    final restarted = open();
    addTearDown(restarted.dispose);
    await restarted.bootstrap();
    expect(restarted.phase.value, AppPhase.login);
  });

  test(
    '记住密码登录搭配 MaterialCredentialStore 时先写凭据再保留会话，canRestore 保持 true',
    () async {
      final materials = syntheticMaterials(offline.MemoryMaterials());
      await materials.probe();
      final accounts = LocalAccountStateStore(materials);
      final vault = PlatformCredentialVault(
        store: MaterialCredentialStore(materials),
      );
      final openClient = FakeBridgeSessionClient();
      final accountClient = FakeBridgeSessionClient(accountId: '2020888')
        ..savedSession = true;
      final adapter = FakeBridgeAdapter(
        openClientFactory: () => openClient,
        accountClientFactory: (_, _) => accountClient,
      );

      final session = AppSession(
        configDir: '/tmp/ubaa-login-can-restore',
        bridge: adapter,
        localAccountStore: accounts,
        credentialVault: vault,
      );
      addTearDown(session.dispose);

      await session.bootstrap();
      expect(session.phase.value, AppPhase.login);

      await session.login(
        const LoginInput(
          username: '2020888',
          password: 'secret',
          rememberPassword: true,
          autoLogin: false,
        ),
        triggerStartupRevalidation: false,
      );

      final retained = await accounts.read();
      expect(retained?.account?.username, '2020888');
      expect(retained?.canRestore, isTrue);
      expect(retained?.generation, 1);
      final saved = await vault.read();
      expect(saved?.username, '2020888');
      expect(saved?.password, 'secret');
    },
  );

  test('切入 AppPhase.home 首帧前已完成纯本地 accountScope 同步，读取失败不阻断启动', () async {
    const graduateHangzhou = AccountScope(
      academic: StudentKind.graduate,
      detectedCampus: CampusArea.hangzhou,
      campusPreference: CampusPreference.auto,
    );
    final client = FakeBridgeSessionClient(
      accountId: 'grad-hz',
      scope: graduateHangzhou,
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-scope-before-home',
      bridge: FakeBridgeAdapter(
        accountClientFactory: (_, _) => client,
        bootstrapByAccount: {
          'grad-hz': sampleBootstrapData(accountId: 'grad-hz'),
        },
      ),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id-grad', username: 'grad-hz'),
      ),
    );
    addTearDown(session.dispose);

    AccountScope? scopeAtHomeFlip;
    AccountScope? storeScopeAtHomeFlip;
    session.phase.addListener(() {
      if (session.phase.value == AppPhase.home) {
        scopeAtHomeFlip = session.accountScope.value;
        storeScopeAtHomeFlip = session.store.accountScopeSnapshot;
      }
    });

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.phase.value, AppPhase.home);
    expect(scopeAtHomeFlip, graduateHangzhou);
    expect(storeScopeAtHomeFlip, graduateHangzhou);

    // accountScope 读取异常时仍能进入主页并记录后台诊断。
    final failing = _FailingScopeClient();
    final fallbackSession = AppSession(
      configDir: '/tmp/ubaa-scope-error',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => failing),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id-err', username: 'err-user'),
      ),
    );
    addTearDown(fallbackSession.dispose);
    await fallbackSession.bootstrap(triggerStartupRevalidation: false);
    expect(fallbackSession.phase.value, AppPhase.home);
    expect(fallbackSession.accountScope.value, initialAccountScope);

    // accountScope 等待期间 session 被释放时，不得再切入 AppPhase.home。
    final gate = Completer<AccountScope>();
    final pendingClient = _PendingScopeClient(gate.future);
    final disposedSession = AppSession(
      configDir: '/tmp/ubaa-scope-disposed',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => pendingClient),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id-dis', username: 'dis-user'),
      ),
    );
    final phases = <AppPhase>[];
    disposedSession.phase.addListener(
      () => phases.add(disposedSession.phase.value),
    );
    final boot = disposedSession.bootstrap(triggerStartupRevalidation: false);
    await pendingClient.requested.future;
    await disposedSession.dispose();
    gate.complete(graduateHangzhou);
    await boot;
    expect(phases, isNot(contains(AppPhase.home)));
  });

  test('切入 AppPhase.home 前完成首页本地 SQLite 槽位原子回填，零网络请求且不产生半状态', () async {
    final client = FakeBridgeSessionClient(
      accountId: '2020002',
      scope: const AccountScope(
        academic: StudentKind.undergraduate,
        detectedCampus: CampusArea.beijing,
        campusPreference: CampusPreference.auto,
      ),
    );
    client.localCoreData[CoreSlotId.scheduleWeeks] =
        const ReadResult<List<Week>>(
          data: [
            Week(
              serialNumber: 17,
              name: '第17周',
              startDate: '2026-12-28',
              endDate: '2027-01-03',
              curWeek: true,
              term: '2026-2027-1',
            ),
          ],
        );
    client.localCoreData[CoreSlotId.exams] = const ReadResult<ExamArrangement>(
      data: ExamArrangement(
        arranged: [Exam(courseName: '软件系统分析与设计')],
        notArranged: [],
      ),
    );
    client.localCoreData[CoreSlotId.spocAssignments] =
        const ReadResult<SpocAssignments>(
          data: SpocAssignments(
            termCode: '2026-2027-1',
            termName: '2026秋',
            assignments: [
              SpocAssignmentSummary(
                assignmentId: 'a1',
                courseId: 'c1',
                title: '实践活动作业',
                courseName: '国家安全',
                submissionStatus: SpocSubmissionStatus.unsubmitted,
                submissionStatusText: '未提交',
              ),
            ],
          ),
        );

    final session = AppSession(
      configDir: '/tmp/ubaa-local-hydrate-before-home',
      bridge: FakeBridgeAdapter(
        accountClientFactory: (_, _) => client,
        bootstrapByAccount: {
          '2020002': sampleBootstrapData(accountId: '2020002'),
        },
      ),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id-2', username: '2020002'),
      ),
    );
    addTearDown(session.dispose);

    ({bool hasWeeks, bool hasExams, bool hasSpoc, int onlineFetches})? atFlip;
    session.phase.addListener(() {
      if (session.phase.value == AppPhase.home) {
        atFlip = (
          hasWeeks: session.store.scheduleWeeks.value.hasData,
          hasExams: session.store.exams.value.hasData,
          hasSpoc: session.store.spocAssignments.value.hasData,
          onlineFetches: client.fetchedCoreSlots.length,
        );
      }
    });

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(atFlip, (
      hasWeeks: true,
      hasExams: true,
      hasSpoc: true,
      onlineFetches: 0,
    ));
  });
}

final class _FailingScopeClient extends FakeBridgeSessionClient {
  @override
  Future<AccountScope> accountScope() async =>
      throw const BackendException(UbaaErrorCode.internalError);
}

final class _PendingScopeClient extends FakeBridgeSessionClient {
  _PendingScopeClient(this._future);
  final Future<AccountScope> _future;
  final Completer<void> requested = Completer<void>();

  @override
  Future<AccountScope> accountScope() {
    if (!requested.isCompleted) requested.complete();
    return _future;
  }
}
