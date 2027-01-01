import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/platform.dart';
import '../support/preference_fake.dart';

void main() {
  test('设备主题跨实例恢复，损坏或失败回落系统主题', () async {
    final values = FakePreferences();
    final store = DevicePreferences(values: values);
    expect(await store.read(), 'system');
    await store.write('dark');
    expect(await DevicePreferences(values: values).read(), 'dark');
    await expectLater(store.write('未知'), throwsArgumentError);
    values.values.updateAll((_, _) => '损坏');
    expect(await store.read(), 'system');
    values.failure = Exception('主题读取失败');
    expect(await store.read(), 'system');
  });
  test('主题色跨实例恢复，缺失、损坏或失败时交给宿主回落默认', () async {
    final values = FakePreferences();
    final store = DevicePreferences(values: values);
    expect(await store.readAccent(), isNull);
    await store.writeAccent('teal');
    expect(await DevicePreferences(values: values).readAccent(), 'teal');
    expect(await store.read(), 'system');
    await expectLater(store.writeAccent('Teal!'), throwsArgumentError);
    values.values.updateAll((_, _) => '损坏');
    expect(await store.readAccent(), isNull);
    values.failure = Exception('主题色读取失败');
    expect(await store.readAccent(), isNull);
  });
}
