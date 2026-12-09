import 'dart:convert';
import 'dart:io';

import 'package:ubaa_app/command.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../../../../packages/ubaa_platform/test/support/shared_account_worker.dart'
    show syntheticWindowsMaterials;
import 'rust_sim_lib.dart';

Future<void> main(List<String> args) async {
  await initializeUxSimRustLibrary();
  final directory = Directory(args.first);
  final materials = SecureMaterialStore(
    transport: syntheticWindowsMaterials(directory),
    coordinator: MaterialCoordinator(directory: directory),
  );
  await materials.probe();
  final runtime = CommandRuntime(
    io: _WorkerIo(),
    openMaterials: (_) async =>
        CommandMaterials(directory: directory.path, materials: materials),
  );
  exit(await runtime.run(['ubaa-cli', '--json', ...args.skip(1)]));
}

final class _WorkerIo implements CommandIO {
  @override
  Future<void> configure({required bool local}) async {}

  @override
  Future<List<int>?> readLine({required bool secret}) async {
    final line = stdin.readLineSync();
    return line == null ? null : utf8.encode('$line\n');
  }

  @override
  Future<List<int>> readBody() => stdin.expand((bytes) => bytes).toList();

  @override
  Future<void> writeStdout(List<int> bytes) async {
    stdout.add(bytes);
    await stdout.flush();
  }

  @override
  Future<void> writeStderr(List<int> bytes) async {
    stderr.add(bytes);
    await stderr.flush();
  }
}
