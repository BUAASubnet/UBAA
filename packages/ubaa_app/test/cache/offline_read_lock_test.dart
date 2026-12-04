import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/agenda/backend.dart';
import 'package:ubaa_app/src/bridge/cache/lifecycle.dart';
import 'package:ubaa_app/src/bridge/context.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_bindings/src/rust/frb_generated.dart' show RustLibApi;
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/recovery.dart' show MemoryMaterials;

void main() {
  setUpAll(() => RustLib.initMock(api: _Api()));

  test('纯只读缓存读取与日程查询不重复触发 Keychain 读取和 commitIfCurrent 写锁', () async {
    final transport = _CountingTransport();
    final materials = syntheticMaterials(transport);
    await materials.probe();
    final accounts = SecureLocalAccountStore(materials);
    await accounts.retain('fixture-user', retainSession: true);
    final snapshot = (await accounts.capture())!;
    final binding = await accounts.bindSnapshot(snapshot);

    final context = BridgeContext(_Client(), configDirectory: '/synthetic')
      ..sharedAccount = binding;
    final agenda = BridgeAgendaBackend(context);

    // 绑定完成之后开始计数。
    transport.indexReads = 0;

    for (var i = 0; i < 10; i++) {
      final value = await bridgeWithOfflineRead(context, () async => i);
      expect(value, i);
      expect(
        await agenda.teachingWeekRule(_weekInput),
        isA<TeachingWeekRule>(),
      );
    }

    // 既不应该每轮调用 2 次 Keychain 读取（总共 40 次），也不应在无外部变更时再次读取 Keychain。
    expect(transport.indexReads, 0);
  });
}

final _weekInput = TeachingWeekInput(
  monday: '2026-09-07',
  first: 1,
  last: 1,
  pattern: TeachingWeekPattern.every,
  weekday: 1,
  hour: 8,
  minute: 0,
  second: 0,
  skips: [],
);

class _CountingTransport extends MemoryMaterials {
  int indexReads = 0;

  @override
  Future<String?> read(String key) async {
    if (key.endsWith('account-index.v1')) indexReads++;
    return super.read(key);
  }
}

class _Api implements RustLibApi {
  @override
  Future<BridgeTeachingWeekRule> crateApiAgendaAgendaTeachingWeekRule({
    required BridgeTeachingWeekInput input,
  }) async => const BridgeTeachingWeekRule(
    start: BridgeAgendaTime(
      rfc3339: '2026-09-07T08:00:00+08:00',
      timezone: 'Asia/Shanghai',
    ),
    rrule: 'FREQ=WEEKLY;COUNT=1',
    exdates: [],
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client implements BridgeClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
