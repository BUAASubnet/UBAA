import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/session/assistant_data.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../services/assistant_storage_fakes.dart';

const _login = LoginInput(
  username: 'fixture-user',
  password: 'fixture-password',
);
const _other = LoginInput(
  username: 'fixture-peer',
  password: 'fixture-password',
);

// 暂停首次开关写入的取锁准备，检查后续选择是否能抢先进入材料事务。
class _SwitchMaterials extends SecureMaterialStore {
  _SwitchMaterials(MemoryMaterials transport)
    : super(
        transport: transport,
        coordinator: syntheticMaterials(transport).coordinator,
      );

  final started = Completer<void>();
  final resume = Completer<void>();
  bool delayNext = false;
  bool overtook = false;

  @override
  Future<T> coordinate<T>(Future<T> Function() action) async {
    if (delayNext) {
      delayNext = false;
      started.complete();
      await resume.future;
    } else if (started.isCompleted && !resume.isCompleted) {
      overtook = true;
    }
    return super.coordinate(action);
  }
}

void main() {
  late SecureLocalAccountStore accounts;
  late AiProfileStore profiles;
  setUp(() async {
    accounts = await savedAccounts() as SecureLocalAccountStore;
    profiles = AiProfileStore.fromSnapshot(
      accounts,
      (await accounts.capture())!,
    );
  });
  Future<AppSession> open() async {
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    return session;
  }

  test('新账号冷启动默认关闭，系统可正常读取学校槽位', () async {
    final session = await open();
    expect(session.phase.value, AppPhase.home);
    expect(session.assistant, isNull);
    expect(session.store.scheduleToday.value.hasData, isTrue);
  });

  test('原有模型服务保持开启和原许可；损坏时不让配置阻塞校园首页', () async {
    await profiles.save(
      const AiProfile(
        id: '',
        name: '合成服务',
        model: 'fixture-model',
        baseUrl: 'https://example.invalid',
        apiKey: 'fixture-key',
      ),
    );
    final session = await open();
    final profile = (await session.assistant!.profiles()).single;
    expect(profile.fullAccess, isFalse);
    expect(profile.campusAccess, isFalse);
    await session.dispose();
    await accounts.materials.write(
      SecureLocalAccountStore.aiProfilesKey(profiles.accountId),
      'invalid',
    );
    final damaged = await open();
    expect(damaged.phase.value, AppPhase.home);
    expect(damaged.assistant, isNull);
  });

  test('关闭立即停止旧服务，重启与重认证保持关闭，重新开启不重登、不改许可', () async {
    final session = await open();
    await session.setAssistantEnabled(true);
    final first = session.assistant!;
    await first.save(
      const AiModelProfile(
        id: '',
        name: '原服务',
        model: 'fixture-model',
        baseUrl: 'https://example.invalid',
      ),
      'fixture-key',
    );
    final selected = (await first.profiles()).single;
    final client = session.activeClient;
    final close = session.setAssistantEnabled(false);
    expect(session.assistant, isNull);
    await expectLater(first.profiles(), throwsA(isA<AiException>()));
    await close;
    expect(session.activeClient, same(client));
    await session.dispose();
    final reopened = await open();
    expect(reopened.assistant, isNull);
    await reopened.reauthenticateInPlace(_login);
    expect(reopened.assistant, isNull);
    final current = reopened.activeClient;
    expect(await reopened.assistantRecipient(), '原服务');
    await reopened.setAssistantEnabled(true);
    expect(reopened.activeClient, same(current));
    final restored = (await reopened.assistant!.profiles()).single;
    expect(restored.id, selected.id);
    expect(restored.campusAccess, isFalse);
    expect(restored.fullAccess, isFalse);
  });

  test('保存开启选择期间关闭，迟到的开启不得重新装配助手', () async {
    final session = await open();
    var changes = 0;
    session.assistantListenable.addListener(() => changes++);
    final enabling = session.setAssistantEnabled(true);
    final disabling = session.setAssistantEnabled(false);
    await Future.wait([enabling, disabling]);
    expect(session.assistant, isNull);
    expect(changes, 0);
    expect(await profiles.assistantEnabled(), isFalse);
  });

  test('开启取锁慢时关闭不能抢写，重启仍保持关闭', () async {
    final materials = _SwitchMaterials(MemoryMaterials());
    await materials.probe();
    accounts = SecureLocalAccountStore(materials);
    await accounts.retain(_login.username, retainSession: true);
    final session = await open();
    materials.delayNext = true;
    final enabling = session.setAssistantEnabled(true);
    await materials.started.future;
    final disabling = session.setAssistantEnabled(false);
    await Future<void>.value();
    materials.resume.complete();
    await Future.wait([enabling, disabling]);
    expect(materials.overtook, isFalse);
    expect(session.assistant, isNull);
    await session.dispose();
    final restarted = await open();
    expect(restarted.assistant, isNull);
  });

  test('账号开关隔离，切回原账号保留选择，退出并清除后恢复默认关闭', () async {
    final session = await open();
    await session.setAssistantEnabled(true);
    await session.login(_other, triggerStartupRevalidation: false);
    expect(session.assistant, isNull);
    await session.login(_login, triggerStartupRevalidation: false);
    expect(session.assistant, isNotNull);
    await session.logout(clearAccount: true);
    await session.login(_login, triggerStartupRevalidation: false);
    expect(session.assistant, isNull);
  });

  test('关闭态清理仅打开本机数据库，清除记忆、同步绑定和档案，不改变开关', () async {
    await profiles.save(
      const AiProfile(
        id: '',
        name: '原服务',
        model: 'fixture',
        baseUrl: 'https://example.invalid',
        apiKey: 'fixture',
      ),
    );
    await profiles.setAssistantEnabled(false);
    final session = await open();
    final history = FakeAiHistory();
    final memories = FakeAiMemories();
    await clearStoredAssistantData(
      profiles,
      configDir: '/fixture',
      current: () => session.assistant == null,
      openHistory: ({required configDir, required accountId}) async {
        expect(accountId, session.localAccountId);
        return history;
      },
      openMemories:
          ({required binding, required history, required accountKey}) async =>
              memories,
    );
    expect(memories.localClears, 1);
    expect(memories.released && history.released, isTrue);
    expect(await profiles.load(), isEmpty);
    expect(session.assistant, isNull);
    expect(await profiles.assistantEnabled(), isFalse);
  });
}
