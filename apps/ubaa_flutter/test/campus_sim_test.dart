import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_platform/shared_accounts.dart'
    show AiProfile, AiProfileStore;
import 'package:ubaa_platform/ubaa_platform.dart';

import '../tool/campus_sim/config.dart';
import '../tool/campus_sim/materials.dart';

final class _Keys implements SecureMaterialTransport {
  final data = <String, String>{};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async => data[key] = value;
  @override
  Future<void> delete(String key) async => data.remove(key);
}

void main() {
  const campus = 'http://127.0.0.1:3245';
  const relay = {
    'baseUrl': 'http://127.0.0.1:3246',
    'model': 'demo',
    'apiKey': 'fixture',
  };
  const original = 'https://example.invalid/0.jpg';
  test('模拟启动在错误库、正式应用或非模拟器上立即停止', () {
    void verify({
      String id = simulationId,
      String marker = simulationHello,
      bool simulator = true,
    }) => verifyRuntime(
      bundleId: id,
      hello: marker,
      macos: false,
      simulator: simulator,
    );
    verify();
    expect(() => verify(id: 'cn.edu.ubaa'), throwsStateError);
    expect(() => verify(marker: 'UBAA FRB 2.13.0 ready'), throwsStateError);
    expect(() => verify(simulator: false), throwsStateError);
  });
  test('仅接受回环原点并精确匹配资源，不按文件名猜测', () async {
    for (final address in [
      'http://localhost:3245',
      '$campus/a',
      'https://example.invalid',
      'http://127.0.0.1:0',
    ]) {
      expect(() => localOrigin(address), throwsStateError);
    }
    final media = SimMedia(localOrigin(campus), {original: '0.jpg'});
    expect(
      media.resolve(Uri.parse(original)).toString(),
      '$campus/__ubaa_sim/media/0.jpg',
    );
    expect(
      () => media.resolve(Uri.parse('https://other.invalid/0.jpg')),
      throwsStateError,
    );
    expect(
      () => SimMedia(localOrigin(campus), {original: '../other'}),
      throwsStateError,
    );
  });
  const first = {...relay, 'recipient': 'A-1', 'name': 'A'};
  const second = {
    'model': 'demo',
    'baseUrl': 'http://127.0.0.1:3247',
    'apiKey': 'second-ticket',
    'recipient': 'B-1',
    'name': 'B',
  };
  const one = 'ubaa.material.v2.ai-profiles.v1.first';
  const two = 'ubaa.material.v2.ai-profiles.v1.second';
  Future<List<Map<String, dynamic>>> rows(
    SimMaterials store,
    String key,
  ) async => (jsonDecode((await store.read(key))!) as List)
      .cast<Map<String, dynamic>>();
  test('重启轮换票据，保留两项独立配置、编辑和权限，删除后不自动恢复', () async {
    final keys = _Keys();
    final store = SimMaterials(keys, [first, second]);
    final initial = await rows(store, one);
    expect(initial.length, 2);
    expect(initial.first, isNot(contains('fullAccess')));
    expect(initial.first['autonomousWrites'], isNot(true));
    expect(initial.first['id'], isNot(initial.last['id']));
    initial.first.addAll({
      'name': '编辑后',
      'autonomousWrites': true,
      'campusAccess': true,
    });
    await store.write(one, jsonEncode(initial));
    expect(keys.data[one], isNot(contains('fixture')));
    expect(keys.data[one], isNot(contains('second-ticket')));
    final next = SimMaterials(keys, [
      {...first, 'apiKey': 'new-ticket'},
      second,
    ]);
    final saved = await rows(next, one);
    expect(saved.first, {...initial.first, 'apiKey': 'new-ticket'});
    expect((await rows(next, two)).first['autonomousWrites'], isNot(true));
    await next.write(one, jsonEncode([saved.last]));
    final restarted = SimMaterials(keys, [first, second]);
    expect(await rows(restarted, one), [saved.last]);
    await restarted.write(one, '[]');
    expect(await SimMaterials(keys, [first, second]).read(one), '[]');
    await restarted.delete(two);
    expect(await restarted.read(two), isNull);
  });
  test('真正更换接收方即使复用端口也换标识、撤销权限，不影响另一项', () async {
    final keys = _Keys();
    final store = SimMaterials(keys, [first, second]);
    final old = await rows(store, one);
    old.first.addAll({'autonomousWrites': true, 'campusAccess': true});
    await store.write(one, jsonEncode(old));
    final next = SimMaterials(keys, [
      {...first, 'recipient': 'A-2', 'apiKey': 'fresh'},
      second,
    ]);
    final saved = await rows(next, one);
    expect(saved.last, old.last);
    expect(saved.first['id'], isNot(old.first['id']));
    expect(saved.first['autonomousWrites'], isNot(true));
    expect(saved.first['campusAccess'], isNot(true));
    expect(saved.first['apiKey'], 'fresh');
    expect(await rows(next, one), saved);
    saved.first['apiKey'] = 'unrelated';
    await expectLater(
      next.write(one, jsonEncode(saved)),
      throwsA(isA<SecureMaterialException>()),
    );
    expect(keys.data[one], isNot(contains('unrelated')));
  });
  if (const bool.fromEnvironment('UBAA_UX_SIM')) {
    test('通过正式账号和模型配置端口跨启动保留选择、授权及空列表', () async {
      final root = await Directory.systemTemp.createTemp('sim-account-');
      addTearDown(() => root.delete(recursive: true));
      final keys = _Keys();
      Future<AiProfileStore> open({bool init = false}) async {
        final materials = SecureMaterialStore(
          coordinator: MaterialCoordinator(directory: root),
          transport: SimMaterials(keys, [first, second], initModels: init),
        );
        await materials.probe();
        final accounts = SecureLocalAccountStore(materials);
        final current =
            await accounts.read() ??
            await accounts.retain('fixture-user', retainSession: true);
        return AiProfileStore(materials, current.account!.id);
      }

      final store = await open();
      final other = (await store.loadBound()).profiles.last;
      await store.select(other.id);
      await store.save(
        AiProfile(
          id: other.id,
          name: '编辑过的 B',
          baseUrl: other.baseUrl,
          model: other.model,
          apiKey: '',
          fullAccess: true,
          campusAccess: true,
        ),
      );
      final restarted = await open();
      final current = (await restarted.loadBound()).profiles.first;
      expect(current.id, other.id);
      expect(current.name, '编辑过的 B');
      expect(current.fullAccess, isTrue);
      expect(current.campusAccess, isTrue);
      await restarted.clear();
      expect((await (await open()).loadBound()).profiles, isEmpty);
      expect(
        (await (await open(init: true)).loadBound()).profiles,
        hasLength(2),
      );
    });
  }
  test('重置只删除本次模拟应用的配置目录', () async {
    final dir = await Directory.systemTemp.createTemp('sim-root-');
    addTearDown(() => dir.delete(recursive: true));
    final unrelated = await File('${dir.path}/keep').create();
    final target = Directory('${dir.path}/UBAA');
    final first = await prepareCampus(
      target,
      localOrigin(campus),
      reset: false,
    );
    expect(first.path, target.path);
    final state = await File('${first.path}/state').create();
    await prepareCampus(target, localOrigin(campus), reset: false);
    expect(await state.exists(), isTrue);
    await prepareCampus(target, localOrigin(campus), reset: true);
    expect(await state.exists(), isFalse);
    expect(await unrelated.exists(), isTrue);
    expect(await File('${first.path}/.ubaa_ux_sim_url').readAsString(), campus);
  });
}
