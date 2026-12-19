import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:ubaa_platform/shared_accounts.dart';

final class SyntheticFileMaterials implements SecureMaterialTransport {
  SyntheticFileMaterials(Directory root)
    : file = File('${root.path}/synthetic_materials.dat');
  final File file;

  Future<Map<String, dynamic>> _load() async {
    if (!await file.exists()) return {};
    final bytes = await file.readAsBytes();
    if (bytes.first != 1) throw const FormatException('合成格式');
    return jsonDecode(utf8.decode(bytes.sublist(1))) as Map<String, dynamic>;
  }

  @override
  Future<String?> read(String key) async => (await _load())[key] as String?;
  @override
  Future<void> write(String key, String value) async => _save(
    await _load()
      ..[key] = value,
  );
  @override
  Future<void> delete(String key) async => _save(
    await _load()
      ..remove(key),
  );

  Future<void> _save(Map<String, dynamic> values) async {
    final pending = File('${file.path}.$pid.pending');
    await pending.writeAsBytes([
      1,
      ...utf8.encode(jsonEncode(values)),
    ], flush: true);
    await pending.rename(file.path);
  }
}

final class _PausingMaterials implements SecureMaterialTransport {
  _PausingMaterials(this.transport);
  final SecureMaterialTransport transport;
  @override
  Future<String?> read(String key) => transport.read(key);
  @override
  Future<void> delete(String key) => transport.delete(key);
  @override
  Future<void> write(String key, String value) async {
    await transport.write(key, value);
    if (key.contains('cache-key.')) {
      stdout.writeln('MUTATION_PENDING:$pid');
      Timer.periodic(const Duration(seconds: 1), (_) {});
      await Completer<void>().future;
    }
  }
}

Future<void> main(List<String> args) async {
  final root = Directory(args[0]);
  final command = args[1];
  // 使用固定材料域解析器；配置目录、路径别名与可执行名称不参与锁域。
  final coordinator = MaterialCoordinator(
    directory: args.length > 3
        ? Directory(args[3])
        : Directory('${root.path}/coordination'),
    waitLimit: command == 'reconcile'
        ? const Duration(seconds: 5)
        : const Duration(milliseconds: 300),
  );
  if (command == 'hold') {
    await coordinator.run(() async {
      stdout.writeln('LOCKED:$pid');
      Timer.periodic(const Duration(seconds: 1), (_) {});
      await Completer<void>().future;
    });
    return;
  }
  final materials = SecureMaterialStore(
    transport: command == 'crash'
        ? _PausingMaterials(SyntheticFileMaterials(root))
        : SyntheticFileMaterials(root),
    coordinator: coordinator,
  );
  final accounts = SecureLocalAccountStore(materials);
  if (command == 'reconcile') {
    await File('${root.path}/ready-${args[2]}').create();
    final gate = File('${root.path}/reconcile-go');
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    while (!await gate.exists()) {
      if (DateTime.now().isAfter(deadline)) throw StateError('等待对账启动超时');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final recovery = await accounts.reconcileForStartup();
    stdout.writeln(recovery?.name ?? 'clean');
    return;
  }
  await materials.probe();
  if (!materials.isAvailable) {
    stdout.writeln('BLOCKED');
    return;
  }
  try {
    switch (command) {
      case 'retain':
        final state = await accounts.retain(args[2], retainSession: true);
        final key = await accounts.cacheKey(state.account!);
        stdout.writeln(
          jsonEncode({
            'id': state.account!.id,
            'key': base64Encode(key),
            'generation': state.generation,
          }),
        );
      case 'signOut':
        await accounts.signOut();
        stdout.writeln('OK');
      case 'switch':
        await accounts.retain('fixture-other', retainSession: true);
        stdout.writeln('OK');
      case 'disable':
        final snapshot = (await accounts.capture())!;
        await accounts.revokeIfCurrent(snapshot);
        stdout.writeln('OK');
      case 'remove':
        final state = (await accounts.read())!;
        await accounts.removeAccount(state.account!.id);
        stdout.writeln('OK');
      case 'crash':
        final state = (await accounts.read())!;
        await accounts.cacheKey(state.account!);
      case 'probe':
        stdout.writeln('OK');
      default:
        throw ArgumentError('未知合成操作');
    }
  } on SecureMaterialCoordinationException {
    stdout.writeln('BLOCKED');
  }
}
