import 'dart:convert';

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

  String? header(String name) => headers.entries
      .where((e) => e.key.toLowerCase() == name)
      .firstOrNull
      ?.value;
  String get cookieHeader => header('cookie') ?? '';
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

  factory SimHttpReply.unsupported(SimRecordedRequest req) =>
      SimHttpReply.text('未模拟该请求', status: 404, finalUrl: req.url);
  factory SimHttpReply.json(Object value) =>
      SimHttpReply.text(jsonEncode(value));

  factory SimHttpReply.download(String name, List<int> bytes) => SimHttpReply(
    bodyBytes: bytes,
    headers: {
      'Content-Type': ['application/octet-stream'],
      'Content-Length': ['${bytes.length}'],
      'Content-Disposition': [
        "attachment; filename*=UTF-8''${Uri.encodeComponent(name)}",
      ],
    },
  );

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
