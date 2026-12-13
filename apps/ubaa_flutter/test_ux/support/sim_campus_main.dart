import 'dart:io';

import 'sim_campus_server.dart';

/// 双端调试使用同一入口，每个实例独占自己的模拟学校状态目录。
Future<void> main(List<String> args) async {
  String? value(String flag) {
    final index = args.indexOf(flag);
    return index < 0 ? null : args[index + 1];
  }

  final fixtures = Directory(value('--fixtures')!);
  final server = await SimCampusServer.start(
    port: int.parse(value('--port') ?? '0'),
    stateDirectory: Directory(value('--state')!),
    reset: args.contains('--reset'),
    loadMedia: (name) => File('${fixtures.path}/$name').readAsBytes(),
    loadFixture: (name) => File('${fixtures.path}/$name').readAsString(),
  );
  server.fault = SimFault.values.byName(value('--fault') ?? 'none');
  stdout.writeln(server.baseUrl);
  await ProcessSignal.sigterm.watch().first;
  await server.close();
}
