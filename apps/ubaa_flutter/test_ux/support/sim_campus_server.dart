import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ubaa_domain/ubaa_domain.dart' show agendaDate, campusDate;

import 'rust_sim_lib.dart';

part 'sim_campus_routes.dart';

/// 记录一条真实穿过 Rust Core `HttpTransport` 发出到回环仿真服务的请求。
final class SimRecordedRequest {
  const SimRecordedRequest({
    required this.route,
    required this.kind,
    required this.method,
    required this.url,
    this.unwrappedUrl,
    required this.headers,
    required this.bodyBytes,
  });

  final String route;
  final String kind;
  final String method;
  final String url;
  final String? unwrappedUrl;
  final Map<String, String> headers;
  final List<int> bodyBytes;

  String get bodyText => utf8.decode(bodyBytes, allowMalformed: true);
}

/// 仿真返回信封。
final class SimHttpReply {
  const SimHttpReply({
    this.status = 200,
    this.finalUrl,
    this.headers = const <String, List<String>>{},
    this.bodyBytes = const <int>[],
    this.errorKind,
    this.errorMessage,
  });

  factory SimHttpReply.text(
    String body, {
    int status = 200,
    String? finalUrl,
    String contentType = 'application/json; charset=utf-8',
    Map<String, List<String>> headers = const <String, List<String>>{},
  }) => SimHttpReply(
    status: status,
    finalUrl: finalUrl,
    headers: <String, List<String>>{
      'Content-Type': <String>[contentType],
      ...headers,
    },
    bodyBytes: utf8.encode(body),
  );

  factory SimHttpReply.redirect(
    String location, {
    String? finalUrl,
    Map<String, List<String>> headers = const <String, List<String>>{},
  }) => SimHttpReply(
    status: 302,
    finalUrl: finalUrl,
    headers: <String, List<String>>{
      'Location': <String>[location],
      ...headers,
    },
  );

  factory SimHttpReply.networkError([String message = '仿真断网']) =>
      SimHttpReply(errorKind: 'network', errorMessage: message);

  final int status;
  final String? finalUrl;
  final Map<String, List<String>> headers;
  final List<int> bodyBytes;
  final String? errorKind;
  final String? errorMessage;

  Map<String, Object?> toJson(String fallbackUrl) => <String, Object?>{
    if (errorKind != null) ...<String, Object?>{
      'error_kind': errorKind,
      'error_message': errorMessage,
    } else ...<String, Object?>{
      'status': status,
      'final_url': finalUrl ?? fallbackUrl,
      'headers': headers,
      'body_base64': base64Encode(bodyBytes),
    },
  };
}

/// 本地可控仿真校园服务器。
///
/// 同时承接：
/// 1. Rust `LoopbackSimTransport` 发出的 `/__ubaa_sim/http` 信封（涵盖直连/WebVPN/iBUAA 全部校园上游）
/// 2. Rust `BridgeAppService` 直连发出的 `/v1/bootstrap`、`/v1/telemetry`、`/v1/erase`
final class SimCampusServer {
  SimCampusServer._(this._server) {
    _routes = SimCampusRoutes(this);
    _server.listen(_handleHttpRequest);
  }

  final HttpServer _server;
  late final SimCampusRoutes _routes;

  final List<SimRecordedRequest> requests = <SimRecordedRequest>[];
  final List<String> appServicePaths = <String>[];
  final Map<String, Completer<void>> _heldPaths = <String, Completer<void>>{};
  final Map<String, Completer<void>> _seenPaths = <String, Completer<void>>{};

  Duration globalDelay = Duration.zero;
  bool failAllNetwork = false;
  bool requireValidCasCookie = true;
  int expireByxtCookieRemaining = 0;
  int libraryRenewTimes = 1;
  int expireBhpanRemaining = 0;
  int expireIbuaaRemaining = 0;
  String ssoUsername = 'fixture-user';
  String ssoSchoolId = 'TEST-0001';
  // 同一次仿真中固定为校园时区的次日，跨午夜刷新也不会改变考试身份。
  final examDate = agendaDate(
    campusDate(DateTime.now()).add(const Duration(days: 1)),
  );
  String examCourseTitle = 'Fixture Exam';
  String examRoom = 'Fixture Room';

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

  static Future<SimCampusServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return SimCampusServer._(server);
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
      if (path == '/__ubaa_sim/http') {
        await _handleLoopbackEnvelope(request);
        return;
      }
      if (path.startsWith('/v1/')) {
        await _handleAppServiceRequest(request);
        return;
      }
      request.response
        ..statusCode = HttpStatus.notFound
        ..write('unknown sim path: $path');
      await request.response.close();
    } on Object catch (error) {
      request.response
        ..statusCode = HttpStatus.internalServerError
        ..write('sim error: $error');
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
    requests.add(recorded);
    await _awaitDelaysAndHolds(recorded.url);
    final reply = failAllNetwork
        ? SimHttpReply.networkError()
        : _routes.dispatch(recorded);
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
    appServicePaths.add(path);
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
