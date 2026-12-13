import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'sim_campus_http.dart';
import 'sim_campus_routes.dart';
import 'sim_campus_state.dart';

export 'sim_campus_http.dart';
export 'sim_campus_routes.dart' show SimCampusRoutes;
export 'sim_campus_state.dart' show CampusFixtures, SimFault;

part 'sim_campus_media.dart';

/// 本地可控仿真校园服务器。
///
/// 同时承接：
/// 1. Rust `LoopbackSimTransport` 发出的 `/__ubaa_sim/http` 信封（涵盖直连/WebVPN/iBUAA 全部校园上游）
/// 2. Rust `BridgeAppService` 直连发出的 `/v1/bootstrap`、`/v1/telemetry`、`/v1/erase`
final class SimCampusServer with CampusRouteSettings {
  SimCampusServer._(this._server, this._assets, this._state, this._loadMedia) {
    _routes = SimCampusRoutes(this);
    _server.listen(_handleHttpRequest);
  }

  final HttpServer _server;
  final Map<String, String> _assets;
  CampusState? _state;

  /// 在既有测试宿主登录前切换为与独立调试入口相同的严格路由。
  CampusFixtures useSchool(Directory directory) {
    final state = _state ??= CampusState(directory, false);
    return state.schoolFor(SimStudent.first, readFixtureText);
  }

  final Future<List<int>> Function(String) _loadMedia;
  late final _media = _mediaManifest(_assets);
  @override
  String readFixtureText(String name) => _assets[name]!;
  int get hangzhouConfirmCount => _state?.confirmations ?? 0;
  int get boyaSignAttempts => _state?.boyaSignAttempts ?? 0;
  int get enrollAttempts => _state?.enrollAttempts ?? 0;
  int get loanAttempts => _state?.loanAttempts ?? 0;
  int get renewAttempts => _state?.renewAttempts ?? 0;
  int get roomSubmitCount => _state?.reservations ?? 0;
  int get assignmentSubmitCount => _state?.submissions ?? 0;
  void reset() => _state?.reset();
  late final SimCampusRoutes _routes;

  final List<SimRecordedRequest> requests = <SimRecordedRequest>[];
  final List<String> appServicePaths = <String>[];
  final Map<String, Completer<void>> _heldPaths = <String, Completer<void>>{};
  final Map<String, Completer<void>> _seenPaths = <String, Completer<void>>{};

  Duration globalDelay = Duration.zero;
  bool failAllNetwork = false;
  Map<String, Object?> appServiceBootstrapPayload = <String, Object?>{
    'schema': 1,
    'update': <String, Object?>{
      'status': 'up_to_date',
      'latest_version': '2.2.0+2200',
      'min_supported_version': '2.0.0',
      'url': 'https://example.invalid/releases',
      'release_notes': null,
    },
    'announcements': <Object?>[],
  };

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  static Future<SimCampusServer> start({
    int port = 0,
    Directory? stateDirectory,
    Future<String> Function(String)? loadFixture,
    Future<List<int>> Function(String)? loadMedia,
    bool reset = false,
  }) async {
    final load = loadFixture ?? _testFixture;
    final assets = <String, String>{};
    for (final name in const [
      'auth/userinfo-success.json',
      'readonly/campus/network.html',
      'readonly/campus/network_packages.html',
      'readonly/campus/profile.json',
      'readonly/campus/items.json',
      'readonly/cgyy-day.json',
      'readonly/cgyy-orders.json',
      'readonly/cgyy-sites.json',
      'readonly/classroom.json',
      'readonly/exam.json',
      'readonly/grades-page.html',
      'readonly/grades.json',
      'readonly/judge-assignments.html',
      'readonly/judge-courses.html',
      'readonly/judge-detail.html',
      'readonly/schedule-terms.json',
      'readonly/schedule-today.json',
      'readonly/schedule-week.json',
      'readonly/schedule-weeks.json',
      'readonly/spoc-detail.json',
      'readonly/spoc-page.json',
      'readonly/spoc_classroom/casapi-direct.json',
      'readonly/spoc_classroom/course-detail.json',
      'readonly/spoc_classroom/course-list.json',
      'readonly/spoc_classroom/course-url-a.json',
      'readonly/spoc_classroom/identity.json',
      'readonly/spoc_classroom/ppt.json',
      'readonly/spoc_classroom/signature-a.json',
      'readonly/spoc_classroom/sub-recording.json',
      'readonly/spoc_classroom/summary.json',
      'readonly/spoc_classroom/transcript.json',
    ]) {
      assets[name] = await load(name);
    }
    final state = stateDirectory == null
        ? null
        : CampusState(stateDirectory, reset);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    return SimCampusServer._(
      server,
      assets,
      state,
      loadMedia ?? (name) => _file(name).readAsBytes(),
    );
  }

  // 旧测试可直接在仓库根目录或 Flutter 应用目录发起；运行入口显式提供资源加载器。
  static Future<String> _testFixture(String name) => _file(name).readAsString();
  static File _file(String name) {
    final base = Directory('fixtures').existsSync()
        ? 'fixtures'
        : '../../fixtures';
    return File('$base/$name');
  }

  /// 将仿真地址与初始网关状态写入配置目录，使 Rust `ux-sim` 客户端自动回环到本机服务。
  Future<void> bindConfigDir(
    Directory configDir, {
    String gatewayState = 'campus',
  }) async {
    await configDir.create(recursive: true);
    await File('${configDir.path}/.ubaa_ux_sim_url').writeAsString(baseUrl);
    await File('${configDir.path}/.ubaa_ux_sim_gateway')
        .writeAsString(gatewayState);
  }

  Future<void> setGatewayState(Directory configDir, String state) =>
      File('${configDir.path}/.ubaa_ux_sim_gateway').writeAsString(state);

  /// 挂起匹配子串的真实上游请求，便于在请求尚未返回时精确断言首屏/加载态 UI。
  void holdPath(String urlSubstring) {
    _heldPaths[urlSubstring] = Completer<void>();
    _seenPaths[urlSubstring] = Completer<void>();
  }

  /// 等待某个被挂起的请求真正到达服务器。
  Future<void> waitUntilRequested(
    String urlSubstring, {
    Duration timeout = const Duration(seconds: 10),
  }) {
    final seen = _seenPaths.putIfAbsent(urlSubstring, Completer<void>.new);
    if (requests.any((req) => req.url.contains(urlSubstring)) &&
        !seen.isCompleted) {
      seen.complete();
    }
    return seen.future.timeout(timeout);
  }

  bool hasPendingRequest(String path) =>
      _heldPaths.containsKey(path) && _seenPaths[path]?.isCompleted == true;

  /// 放行被挂起的请求。
  void releasePath(String urlSubstring) {
    final completer = _heldPaths.remove(urlSubstring);
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  /// 放行所有挂起请求（通常在测试清理阶段调用）。
  void releaseAll() {
    for (final completer in _heldPaths.values) {
      if (!completer.isCompleted) completer.complete();
    }
    _heldPaths.clear();
  }

  Future<void> close() async {
    releaseAll();
    await _server.close(force: true);
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (path.startsWith('/__ubaa_sim/media') &&
          (request.method == 'GET' || request.method == 'HEAD')) {
        await _serveMedia(request);
        return;
      }
      if (path == '/__ubaa_sim/http' && request.method == 'POST') {
        await _handleLoopbackEnvelope(request);
        return;
      }
      if (path.startsWith('/v1/')) {
        await _handleAppServiceRequest(request);
        return;
      }
      request.response
        ..statusCode = HttpStatus.notFound
        ..write('未登记的模拟路径');
      await request.response.close();
    } on Object {
      request.response
        ..statusCode = HttpStatus.internalServerError
        ..write('模拟请求处理失败');
      await request.response.close();
    }
  }

  Future<void> _handleLoopbackEnvelope(HttpRequest request) async {
    final body = await utf8.decoder.bind(request).join();
    final json = jsonDecode(body) as Map<String, Object?>;
    final rawHeaders = (json['headers'] as Map<String, Object?>?) ?? const {};
    final headers = <String, String>{
      for (final entry in rawHeaders.entries) entry.key: entry.value.toString(),
    };
    final recorded = SimRecordedRequest(
      route: (json['route'] ?? 'direct').toString(),
      kind: (json['kind'] ?? 'execute').toString(),
      method: (json['method'] ?? 'GET').toString(),
      url: (json['url'] ?? '').toString(),
      unwrappedUrl: json['unwrapped_url']?.toString(),
      headers: headers,
      bodyBytes: base64Decode((json['body_base64'] ?? '').toString()),
    );
    if (_state == null) requests.add(recorded);
    _state?.observe(recorded);
    await _awaitDelaysAndHolds(recorded.url);
    final reply = switch (fault) {
      SimFault.offline => SimHttpReply.networkError(),
      SimFault.timeout => const SimHttpReply(
        errorKind: 'timeout',
        errorMessage: '模拟请求超时',
      ),
      _ when failAllNetwork => SimHttpReply.networkError(),
      _ when _state != null => _routes.dynamicReply(recorded, _state!),
      _ => _routes.dispatch(recorded),
    };
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(reply.toJson(recorded.url)));
    await request.response.close();
  }

  Future<void> _awaitDelaysAndHolds(String url) async {
    for (final entry in _seenPaths.entries) {
      if (url.contains(entry.key) && !entry.value.isCompleted) {
        entry.value.complete();
      }
    }
    for (final entry in _heldPaths.entries.toList(growable: false)) {
      if (url.contains(entry.key)) {
        await entry.value.future;
      }
    }
    if (globalDelay > Duration.zero) {
      await Future<void>.delayed(globalDelay);
    }
  }

  Future<void> _handleAppServiceRequest(HttpRequest request) async {
    final path = request.uri.path;
    if (_state == null) appServicePaths.add(path);
    await _awaitDelaysAndHolds(path);
    if (failAllNetwork) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }
    if (path == '/v1/bootstrap') {
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(appServiceBootstrapPayload));
      await request.response.close();
      return;
    }
    if (path == '/v1/telemetry' || path == '/v1/erase') {
      await request.drain<void>();
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(<String, Object?>{'ok': true}));
      await request.response.close();
      return;
    }
    request.response.statusCode = HttpStatus.notFound;
    await request.response.close();
  }
}
