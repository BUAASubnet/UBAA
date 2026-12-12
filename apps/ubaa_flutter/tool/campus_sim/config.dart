import 'dart:convert';
import 'dart:io';

const simulationId = 'cn.edu.ubaa.campussim';
const simulationHello = 'UBAA FRB 2.13.0 ux-sim';

void verifyRuntime({
  required String bundleId,
  required String hello,
  required bool macos,
  required bool simulator,
}) {
  if (bundleId != simulationId) throw StateError('校验应用标识');
  if (hello != simulationHello) throw StateError('校验调试库标识');
  if (!(macos || simulator)) throw StateError('校验运行设备');
}

Uri localOrigin(String address) {
  final uri = Uri.tryParse(address);
  if (uri == null ||
      uri.port < 1 ||
      uri.port > 65535 ||
      address != 'http://127.0.0.1:${uri.port}') {
    throw StateError('模拟校园只接受本机回环原点');
  }
  return uri;
}

Future<Directory> prepareCampus(
  Directory dir,
  Uri campus, {
  required bool reset,
}) async {
  if (reset && await dir.exists()) await dir.delete(recursive: true);
  await dir.create(recursive: true);
  await File('${dir.path}/.ubaa_ux_sim_url').writeAsString(campus.toString());
  await File('${dir.path}/.ubaa_ux_sim_gateway').writeAsString('campus');
  return dir;
}

Future<Object?> _load(HttpClient client, Uri url, {String? code}) async {
  final request = code == null
      ? await client.getUrl(url)
      : await client.postUrl(url);
  request.followRedirects = false;
  if (code != null) {
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $code');
  }
  final response = await request.close();
  if (response.statusCode != 200) throw StateError('模拟校园服务不可用');
  return jsonDecode(await response.transform(utf8.decoder).join());
}

Future<({SimMedia media, List<Map<String, String>> profiles})>
bootstrapSimulation(Uri campus, Map<String, String> env) async {
  final broker = localOrigin('http://127.0.0.1:${env['UBAA_SIM_PORT']}');
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..findProxy = (_) => 'DIRECT';
  try {
    final manifest = await _load(
      client,
      campus.resolve('/__ubaa_sim/media-manifest'),
    );
    final data = await _load(client, broker, code: env['UBAA_SIM_CODE']!);
    final profiles = [
      for (final row in data as List) Map<String, String>.from(row as Map),
    ];
    if (profiles.length != 2 ||
        profiles.first['baseUrl'] == profiles.last['baseUrl'] ||
        profiles.first['recipient'] == profiles.last['recipient']) {
      throw StateError('需要两个独立的模拟收件方');
    }
    for (final profile in profiles) {
      localOrigin(profile['baseUrl']!);
      if (profile['model']!.isEmpty ||
          profile['apiKey']!.isEmpty ||
          profile['recipient']!.isEmpty) {
        throw StateError('模型中继未启动');
      }
    }
    return (
      media: SimMedia(campus, Map<String, String>.from(manifest as Map)),
      profiles: profiles,
    );
  } finally {
    client.close(force: true);
  }
}

/// Flutter 图片和原生播放器只使用清单中精确匹配的合成媒体。
final class SimMedia extends HttpOverrides {
  SimMedia(this._origin, this._manifest) {
    localOrigin(_origin.toString());
    if (_manifest.isEmpty || !_manifest.values.every(_allowed.contains)) {
      throw StateError('媒体清单无效');
    }
  }
  static const _allowed = {
    '0.jpg',
    '12000.jpg',
    'TEST_TEACHER_1920_1080.mp4',
    'TEST_PPT_1920_1080.mp4',
  };
  final Uri _origin;
  final Map<String, String> _manifest;
  Uri resolve(Uri original) {
    final name = _manifest[original.toString()];
    if (name == null) throw StateError('没有对应的模拟媒体');
    return _origin.resolve('/__ubaa_sim/media/$name');
  }

  @override
  HttpClient createHttpClient(SecurityContext? context) => _Images(
    super.createHttpClient(context)..findProxy = (_) => 'DIRECT',
    this,
  );

  // 播放器只打开文件，避免原生网络栈访问媒体链接或跟随跳转。
  Future<File> video(Uri source, Directory directory) async {
    final url = resolve(source);
    final name = url.pathSegments.last;
    if (!name.endsWith('.mp4')) throw StateError('缺少模拟回放');
    final client = super.createHttpClient(null)..findProxy = (_) => 'DIRECT';
    try {
      final request = await client.getUrl(url)
        ..followRedirects = false;
      final response = await request.close();
      if (response.statusCode != 200) throw StateError('模拟回放不可用');
      final output = File('${directory.path}/$name');
      await response.pipe(output.openWrite());
      return output;
    } finally {
      client.close(force: true);
    }
  }
}

final class _Images implements HttpClient {
  _Images(this._client, this._media);
  final HttpClient _client;
  final SimMedia _media;
  @override
  set autoUncompress(bool value) => _client.autoUncompress = value;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      await _client.getUrl(_media.resolve(url))
        ..followRedirects = false;
  @override
  void close({bool force = false}) => _client.close(force: force);
  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('模拟校园禁止直接联网');
}
