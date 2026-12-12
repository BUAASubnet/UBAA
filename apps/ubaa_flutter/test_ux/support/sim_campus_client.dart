import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'real_stack_app.dart';
import 'sim_campus_server.dart';

Future<AppSession> login(RealStackTestEnv stack, String username) async {
  final session = AppSession(
    configDir: stack.configDir.path,
    bridge: LiveBridgeAdapter(configDirOverride: stack.configDir.path),
    localAccountStore: stack.localAccountStore,
    credentialVault: stack.credentialVault,
  );
  addTearDown(session.dispose);
  await session.bootstrap(triggerStartupRevalidation: false);
  await session.login(
    LoginInput(
      username: username,
      password: 'fixture-password',
      rememberPassword: true,
    ),
    triggerStartupRevalidation: false,
  );
  expect(session.store.activeBridgeClient, isNotNull, reason: '合成学生应能进入正式账号会话');
  return session;
}

Future<SimCampusServer> openSchool([Directory? dir]) async {
  final folder = dir ?? await Directory.systemTemp.createTemp('school-');
  if (dir == null) addTearDown(() => folder.delete(recursive: true));
  final server = await SimCampusServer.start(stateDirectory: folder);
  addTearDown(server.close);
  return server;
}

Future<BridgeSessionClient> student(
  SimCampusServer server, [
  String username = 'fixture-user',
]) async {
  final stack = await RealStackTestEnv.create();
  addTearDown(stack.dispose);
  await server.bindConfigDir(stack.configDir);
  return (await login(stack, username)).store.activeBridgeClient!;
}

Future<FeatureResult> read(
  BridgeSessionClient c,
  DynamicResourceKey key,
) async => await c.fetchDynamicSlot(key, forceRefresh: true) as FeatureResult;
