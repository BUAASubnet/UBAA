import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/memory_stores.dart';

import 'support/preference_fake.dart';

void main() {
  const first = 'fixture-user';
  const second = 'fixture-user-2';

  for (final (name, createStore)
      in <(String, CampusPreferenceStore Function())>[
        ('内存', MemoryCampusPreferenceStore.new),
        (
          '持久化',
          () => PreferencesCampusPreferenceStore(
            scope: 'synthetic',
            values: MemoryPreferenceValues(),
          ),
        ),
      ]) {
    test('$name偏好按账号读写和清除，自动模式恢复默认值', () async {
      final store = createStore();
      expect(await store.read(first), CampusPreference.auto);
      await store.write(first, CampusPreference.hangzhou);
      await store.write(second, CampusPreference.beijing);
      expect(await store.read(first), CampusPreference.hangzhou);
      await store.write(first, CampusPreference.auto);
      expect(await store.read(first), CampusPreference.auto);
      expect(await store.read(second), CampusPreference.beijing);
      await store.clearAccount(second);
      expect(await store.read(second), CampusPreference.auto);
    });
  }

  test('持久化偏好跨实例恢复，配置空间隔离，自动模式删除记录', () async {
    final values = FakePreferences();
    PreferencesCampusPreferenceStore open([String scope = 'synthetic']) =>
        PreferencesCampusPreferenceStore(scope: scope, values: values);
    await open().write(first, CampusPreference.hangzhou);
    expect(values.values.values.single, '"hangzhou"');
    expect(await open().read(first), CampusPreference.hangzhou);
    expect(await open('other').read(first), CampusPreference.auto);
    await open().write(first, CampusPreference.auto);
    expect(values.values, isEmpty);
  });

  test('迁移旧账号偏好，保留稳定键已有的设置', () async {
    final store = PreferencesCampusPreferenceStore(
      scope: 'synthetic',
      values: MemoryPreferenceValues(),
    );
    await store.write(first, CampusPreference.hangzhou);
    expect(await store.migrateAccount(first, second), isTrue);
    expect(await store.read(first), CampusPreference.auto);
    expect(await store.read(second), CampusPreference.hangzhou);
    await store.write(first, CampusPreference.beijing);
    expect(await store.migrateAccount(first, second), isFalse);
    expect(await store.read(first), CampusPreference.auto);
    expect(await store.read(second), CampusPreference.hangzhou);
  });

  test('损坏的偏好只返回固定错误，可用自动模式清除', () async {
    final values = FakePreferences();
    final store = PreferencesCampusPreferenceStore(
      scope: 'synthetic',
      values: values,
    );
    await store.write(first, CampusPreference.beijing);
    final key = values.values.keys.single;
    for (final raw in ['{', '42', '"fixture-unknown"']) {
      values.values[key] = raw;
      await expectLater(
        store.read(first),
        throwsA(
          isA<FormatException>()
              .having((error) => error.message, '错误文案', '校区偏好格式无效')
              .having((error) => error.source, '原始值', isNull),
        ),
      );
    }
    await store.write(first, CampusPreference.auto);
    expect(await store.read(first), CampusPreference.auto);
    expect(values.values, isEmpty);
  });
}
