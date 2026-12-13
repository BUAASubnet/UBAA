import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tool/campus_sim/config.dart';
import '../tool/campus_sim/main.dart' show withKeychainNotice;
import '../tool/campus_sim/materials.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final campus = localOrigin('http://127.0.0.1:3234');
  late ValueNotifier<String?> notice;
  late Directory root;
  late Directory first;
  late Directory second;
  final calls = <(String, String)>[];
  Future<Object?> Function(MethodCall)? response;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    notice = ValueNotifier(null);
    root = await Directory.systemTemp.createTemp('sim-keychain-');
    first = Directory('${root.path}/first');
    second = Directory('${root.path}/second');
    calls.clear();
    response = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final options = call.arguments['options'] as Map;
      if (defaultTargetPlatform == TargetPlatform.macOS) {
        expect(options['usesDataProtectionKeychain'], 'false');
      } else {
        expect(options['accessibility'], 'first_unlock_this_device');
      }
      calls.add((call.method, options['accountName'] as String));
      return response?.call(call);
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
    await root.delete(recursive: true);
  });

  Future<SimKeychain> open(Directory dir, {bool reset = false}) =>
      SimKeychain.prepareMac(dir, campus, reset: reset, notice: notice);

  Future<String> service(Directory dir, {bool reset = false}) async {
    final keys = await open(dir, reset: reset);
    await keys.read('fixture');
    return calls.last.$2;
  }

  test('不同目录独享服务，重启保留，显式重置仅删除本目录旧服务', () async {
    final a = await service(first);
    final b = await service(second);
    expect(a, isNot(b));
    expect(a, startsWith('$simulationId.'));
    expect(await service(first), a);
    final keys = await open(first);
    await keys.write('fixture', 'synthetic');
    await keys.delete('fixture');
    expect(calls.last, ('delete', a));
    expect(calls[calls.length - 2], ('write', a));
    final next = await service(first, reset: true);
    expect(next, isNot(a));
    expect(await service(first), next);
    expect(await service(second), b);
    expect(calls.where((c) => c.$1 == 'deleteAll'), [('deleteAll', a)]);
  });

  test('旧目录没有标识时停止，不读删历史共享服务', () async {
    await first.create();
    final history = await File('${first.path}/history').create();
    await expectLater(
      open(first),
      throwsA(
        isA<StateError>().having((e) => e.message, '说明', contains('--reset')),
      ),
    );
    expect(await history.exists(), isTrue);
    expect(calls, isEmpty);
    final next = await service(first, reset: true);
    expect(next, isNot(simulationId));
    expect(calls, [('read', next)]);
    expect(await history.exists(), isFalse);
  });

  test('拒绝清理时保留目录和原标识，不自动重试或换新', () async {
    final a = await service(first);
    final history = await File('${first.path}/history').create();
    response = (_) async => throw PlatformException(code: 'denied');
    await expectLater(
      open(first, reset: true),
      throwsA(isA<PlatformException>()),
    );
    expect(await history.exists(), isTrue);
    response = null;
    expect(await service(first), a);
    expect(calls.where((c) => c.$1 == 'deleteAll'), [('deleteAll', a)]);
  });

  test('标识被复制或损坏时不能读取或清理其他服务', () async {
    final a = await service(first);
    await second.create();
    final marker = File('${second.path}/.campus-keychain');
    await File('${first.path}/.campus-keychain').copy(marker.path);
    for (final corrupt in [false, true]) {
      if (corrupt) await marker.writeAsString('invalid');
      calls.clear();
      await expectLater(open(second), throwsStateError);
      expect(calls, isEmpty);
      final next = await service(second, reset: true);
      expect(next, isNot(a));
      expect(calls, [('read', next)]);
    }
    expect(await service(first), a);
  });

  test('iOS 仍使用原模拟服务和解锁策略', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final keys = await SimKeychain.prepareIos(reset: true);
    await keys.read('fixture');
    expect(calls, [('deleteAll', simulationId), ('read', simulationId)]);
  });

  testWidgets('等待授权时提示，结束后继续，拒绝不改标识', (tester) async {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: withKeychainNotice(notice, const Text('模拟首页')),
      ),
    );
    final keys = await tester.runAsync(() => open(first));
    final wait = Completer<Object?>();
    response = (_) => wait.future;
    final result = keys!.read('fixture');
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.textContaining('等待 macOS 钥匙串'), findsOneWidget);
    expect(notice.value, contains('Ctrl+C'));
    expect(calls, hasLength(1));
    wait.complete(null);
    await tester.pump();
    expect(await result, isNull);
    expect(notice.value, isNull);
    await tester.pump();
    expect(find.textContaining('等待 macOS 钥匙串'), findsNothing);
    expect(find.text('模拟首页'), findsOneWidget);
    response = (_) async => throw PlatformException(code: 'denied');
    await expectLater(keys.read('fixture'), throwsA(isA<PlatformException>()));
    await tester.pump();
    expect(find.textContaining('检查系统授权'), findsOneWidget);
    expect(calls.last, calls.first);
    expect(calls, hasLength(2));
  });
}
