import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import 'assistant_agenda_fakes.dart';

const _draft = AiModelProfile(
  id: '',
  name: '合成服务',
  baseUrl: 'https://example.invalid/v1',
  model: 'demo',
);
const _probe = (
  streaming: false,
  tools: true,
  nonStreaming: true,
  structuredOutput: null,
);

void main() {
  late AiProfileStore store;
  late AccountAssistant service;
  late SecureMaterialStore materials;
  late String slot;
  late FakeAssistantTurn turn;
  late List<String> keys;
  setUp(() async {
    final accounts = await savedAccounts() as SecureLocalAccountStore;
    store = AiProfileStore.fromSnapshot(accounts, (await accounts.capture())!);
    materials = accounts.materials;
    slot = SecureLocalAccountStore.aiProfilesKey(store.accountId);
    turn = FakeAssistantTurn();
    keys = [];
    service = AccountAssistant(
      store,
      configDir: '/fixture',
      open:
          ({
            required binding,
            required baseUrl,
            required apiKey,
            required options,
            required model,
          }) async {
            keys.add(apiKey);
            return turn;
          },
    );
    addTearDown(service.dispose);
  });
  Future<AiModelProfile> current() async => (await service.profiles()).first;

  test('新建可明确授权日常类别和连续办理，不授予敏感、旧校园查询和旧自主写入', () async {
    final draft = _draft.copyWith(
      permissions: AiProfilePermissions.daily(automatic: true),
      dialect: AiDialect.deepSeek,
    );
    expect(draft.requiresConfirmation(null), isTrue);
    await service.save(draft, 'fixture-a');
    final selected = await current();
    for (final category in AiDataCategory.values) {
      expect(
        selected.allows(category),
        !category.sensitive,
        reason: category.name,
      );
    }
    expect(selected.automatic, isTrue);
    expect(selected.dialect, AiDialect.deepSeek);
    expect(selected.campusAccess || selected.fullAccess, isFalse);
    expect(keys, isEmpty);
  });

  test('旧许可仅沿用旧路径，拒绝扩权后可记住选择；新权限不作用于旧操作', () async {
    await materials.write(
      slot,
      jsonEncode([
        {
          'id': 'old',
          'name': '旧配置',
          'baseUrl': _draft.baseUrl,
          'model': 'demo',
          'apiKey': 'fixture-a',
          'campusAccess': true,
          'autonomousWrites': true,
        },
      ]),
    );
    final old = await current();
    expect(old.fullAccess && old.campusAccess, isTrue);
    expect(old.permissions, isNull);
    expect(old.automatic, isFalse);
    expect(AiDataCategory.values.where(old.allows), isEmpty);
    expect(
      old
          .copyWith(permissions: AiProfilePermissions.daily())
          .requiresConfirmation(old),
      isTrue,
    );
    await service.save(old.copyWith(permissions: AiProfilePermissions()), null);
    final kept = await current();
    expect(kept.permissions, isNotNull);
    expect(kept.fullAccess && kept.campusAccess, isTrue);
    expect(kept.automatic, isFalse);
    expect(AiDataCategory.values.where(kept.allows), isEmpty);
  });

  test('两份授权各归其主，同地址改模型及旧编辑路径保留日常授权，扩权和撤权可区分', () async {
    final firstGrant = AiProfilePermissions(
      categories: [AiDataCategory.loans, AiDataCategory.agenda],
    );
    await service.save(
      _draft.copyWith(
        permissions: firstGrant,
        dialect: AiDialect.openRouter,
        probe: _probe,
      ),
      'fixture-a',
    );
    final a = await current();
    final secondGrant = AiProfilePermissions(
      categories: [
        AiDataCategory.calendar,
        AiDataCategory.venues,
        AiDataCategory.finance,
      ],
    );
    await service.save(
      _draft.copyWith(name: '乙', permissions: secondGrant),
      'fixture-b',
    );
    final b = await current();
    await service.select(a.id);
    final renamed = (await current()).copyWith(
      model: 'other',
      baseUrl: 'https://EXAMPLE.invalid:443/',
    );
    expect(renamed.requiresConfirmation(a), isFalse);
    await service.save(renamed, null);
    final updated = await current();
    expect(updated.id, a.id);
    expect(updated.permissions!.categories, firstGrant.categories);
    expect(updated.probe, isNull);
    await service.save(
      AiModelProfile(id: a.id, name: '旧表单', baseUrl: a.baseUrl, model: 'next'),
      null,
    );
    final edited = await current();
    expect(edited.dialect, AiDialect.openRouter);
    expect(edited.permissions!.categories, firstGrant.categories);
    expect(
      edited.copyWith(permissions: secondGrant).requiresConfirmation(edited),
      isTrue,
    );
    await service.select(b.id);
    expect((await current()).permissions!.categories, secondGrant.categories);
    expect((await current()).allows(AiDataCategory.loans), isFalse);
    expect(
      b.copyWith(permissions: AiProfilePermissions()).requiresConfirmation(b),
      isFalse,
    );
    expect(
      b
          .copyWith(permissions: AiProfilePermissions(automatic: true))
          .requiresConfirmation(b),
      isTrue,
    );
  });

  test('任务核对当前配置和每个类别，拒绝缺项、撤权和旧选择', () async {
    const required = [
      AiDataCategory.calendar,
      AiDataCategory.venues,
      AiDataCategory.agenda,
    ];
    await service.save(
      _draft.copyWith(
        permissions: AiProfilePermissions(
          categories: required,
          automatic: true,
        ),
      ),
      'fixture',
    );
    final selected = await current();
    await service.requireProfile(
      selected,
      categories: required,
      automatic: true,
    );
    final denied = throwsA(isA<AiException>());
    await expectLater(
      service.requireProfile(selected, categories: [AiDataCategory.loans]),
      denied,
    );
    await service.save(
      selected.copyWith(
        permissions: AiProfilePermissions(categories: required),
      ),
      null,
    );
    await expectLater(
      service.requireProfile(selected, categories: required),
      denied,
    );
    await expectLater(
      service.requireProfile(await current(), automatic: true),
      denied,
    );
    expect(keys, isEmpty);
  });

  test('换路径必须换凭据并清空权限与探测，本机地址不会继承远端密钥', () async {
    await service.save(
      _draft.copyWith(
        permissions: AiProfilePermissions.daily(automatic: true),
        probe: _probe,
      ),
      'fixture-a',
    );
    final saved = await current();
    final changed = saved.copyWith(baseUrl: 'https://example.invalid/v2');
    expect(changed.requiresConfirmation(saved), isTrue);
    for (final key in [null, ' fixture-a ']) {
      await expectLater(
        service.save(changed, key),
        throwsA(isA<AiException>()),
      );
      await expectLater(
        service.test(changed, key),
        throwsA(isA<AiException>()),
      );
    }
    final local = AiModelProfile(
      id: saved.id,
      name: saved.name,
      model: saved.model,
      fullAccess: true,
      campusAccess: true,
      permissions: saved.permissions,
      probe: saved.probe,
      baseUrl: 'http://127.0.0.1:11434',
      dialect: AiDialect.ollama,
    );
    await expectLater(
      service.test(local, 'fixture-a'),
      throwsA(isA<AiException>()),
    );
    expect(keys, isEmpty);
    await service.save(local, null);
    final actual = await current();
    expect(actual.id, isNot(saved.id));
    expect(actual.permissions, isNull);
    expect(actual.probe, isNull);
    expect((await store.load()).single.apiKey, isEmpty);
    expect(
      actual.automatic || actual.fullAccess || actual.campusAccess,
      isFalse,
    );
    await expectLater(
      service.test(local, 'fixture-a'),
      throwsA(isA<AiException>()),
    );
    final probing = service.test(actual, null);
    await turn.started.future;
    expect(keys, ['']);
    turn.capability.complete(
      const BridgeAiCapabilities(
        streaming: false,
        tools: true,
        nonStreaming: true,
        streamFailure: BridgeAiProviderIssue.invalidResponse,
      ),
    );
    await probing;
    expect((await current()).probe, _probe);
  });

  test('探测记录不保存诊断正文，单段文本不推断普通模式，换密钥或方言后失效', () async {
    await service.save(_draft, 'fixture-a');
    final selected = await current();
    final probing = service.test(selected, null);
    await turn.started.future;
    turn.capability.complete(
      const BridgeAiCapabilities(
        streaming: false,
        tools: false,
        nonStreaming: false,
        toolFailure: BridgeAiProviderIssue.rateLimited,
      ),
    );
    final report = await probing;
    final probed = await current();
    expect(probed.probe!.nonStreaming, isFalse);
    expect(await materials.read(slot), isNot(contains(report.toolIssue!)));
    await service.save(probed.copyWith(dialect: AiDialect.moonshot), null);
    expect((await current()).probe, isNull);
    await service.save((await current()).copyWith(probe: _probe), null);
    expect((await current()).probe, _probe);
    await service.save(await current(), 'fixture-b');
    expect((await current()).probe, isNull);
  });

  test('探测回写不覆盖另一实例的撤权，也不写入已轮换密钥的连接', () async {
    await service.save(
      _draft.copyWith(permissions: AiProfilePermissions.daily(automatic: true)),
      'fixture-a',
    );
    final saved = (await store.load()).single;
    final pending = service.test(await current(), null);
    await turn.started.future;
    await store.save(
      AiProfile(
        id: saved.id,
        name: '改名',
        model: saved.model,
        baseUrl: saved.baseUrl,
        apiKey: '',
        permissions: AiProfilePermissions(),
      ),
    );
    turn.capability.complete(
      const BridgeAiCapabilities(
        streaming: true,
        tools: true,
        nonStreaming: false,
      ),
    );
    await pending;
    final revoked = await current();
    expect(revoked.name, '改名');
    expect(revoked.permissions!.categories, isEmpty);
    expect(revoked.automatic, isFalse);
    expect(revoked.probe!.streaming, isTrue);
    await service.save(revoked, 'fixture-b');
    await store.recordProbe(saved, _probe);
    expect((await current()).probe, isNull);
  });

  test('新档未保存时探测不写配置，明确保存只持久化能力和选定的资料', () async {
    final pending = service.test(_draft, 'fixture-a');
    await turn.started.future;
    turn.capability.complete(
      const BridgeAiCapabilities(
        streaming: true,
        tools: true,
        nonStreaming: false,
      ),
    );
    final result = await pending;
    expect(await service.profiles(), isEmpty);
    final draft = _draft.copyWith(
      permissions: AiProfilePermissions(categories: [AiDataCategory.loans]),
      probe: result.record,
    );
    await service.save(draft, 'fixture-a');
    final selected = await current();
    expect(selected.probe, result.record);
    expect(selected.allows(AiDataCategory.loans), isTrue);
    expect(selected.allows(AiDataCategory.finance), isFalse);
    expect(
      selected.automatic || selected.campusAccess || selected.fullAccess,
      isFalse,
    );
  });

  test('单条损坏或标识冲突仅隔离问题条目，选择和修改有效配置不覆盖原件', () async {
    final valid = {
      'name': '服务',
      'baseUrl': _draft.baseUrl,
      'model': 'demo',
      'apiKey': 'fixture-a',
    };
    final bad = [
      {'id': 'bad', 'apiKey': 'fixture-b'},
      {...valid, 'id': 'duplicate'},
      {...valid, 'id': 'duplicate', 'baseUrl': 'https://other.invalid'},
    ];
    await materials.write(
      slot,
      jsonEncode([
        ...bad,
        {...valid, 'id': 'a'},
        {...valid, 'id': 'b'},
      ]),
    );
    expect((await service.profiles()).map((p) => p.id), ['a', 'b']);
    await service.select('b');
    await service.save((await current()).copyWith(name: '改名'), null);
    expect((await current()).name, '改名');
    expect((jsonDecode((await materials.read(slot))!) as List).skip(2), bad);
    await store.clear();
    expect(await store.load(), isEmpty);
  });
}
