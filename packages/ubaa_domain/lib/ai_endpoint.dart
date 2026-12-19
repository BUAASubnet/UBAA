import 'src/ai_provider.dart';

export 'src/ai_provider.dart';

/// 服务设置与本机材料使用同一地址规则。
bool validAiEndpoint(String address) => _endpoint(address) != null;

/// 仅有效的本机端点可以省略密钥。是否免密与所选预设无关。
bool aiEndpointRequiresKey(String address) => !_local(_endpoint(address)?.host);

/// 按 Rust 最终使用的服务前缀比较。无效地址不能继承密钥或授权。
bool sameAiEndpoint(
  String a,
  String b, {
  AiProtocol protocol = AiProtocol.openAiChat,
  AiProtocol? previous,
}) {
  final base = _baseUrl(a, previous ?? protocol);
  return base != null && base == _baseUrl(b, protocol);
}

/// 按完整地址回显预设，不覆盖用户已选的方言或模型。
AiProviderPreset aiProviderPresetFor(
  String address, {
  AiProtocol protocol = AiProtocol.openAiChat,
}) {
  final base = _baseUrl(address, protocol);
  if (base == null) return AiProviderPreset.custom;
  for (final preset in AiProviderPreset.values) {
    if (preset.protocol == protocol &&
        _baseUrl(preset.baseUrl, protocol) == base) {
      return preset;
    }
  }
  return AiProviderPreset.custom;
}

bool _local(String? host) => host == 'localhost' || host == '127.0.0.1';

Uri? _endpoint(String address) {
  final text = address.trim();
  final url = Uri.tryParse(text);
  if (url == null ||
      url.host.isEmpty ||
      url.port < 1 ||
      url.port > 65535 ||
      url.hasQuery ||
      url.hasFragment ||
      text.contains(RegExp(r'[\x00-\x20\x7f\\]'))) {
    return null;
  }
  // Uri 会丢弃空用户信息的 @，也会解码主机名中的转义字符。
  final authority = text.split('/')[2];
  if (authority.contains(RegExp(r'[@%]')) || authority.endsWith(':')) {
    return null;
  }
  if (url.scheme == 'https') return url;
  if (url.scheme != 'http' || !_local(url.host)) return null;

  // 模拟中继仍只接受调试入口指定的 IPv4 回环原点。
  const simulation =
      bool.fromEnvironment('UBAA_UX_SIM') &&
      !bool.fromEnvironment('dart.vm.product') &&
      !bool.fromEnvironment('dart.vm.profile');
  if (simulation && address != 'http://127.0.0.1:${url.port}') {
    return null;
  }
  return url;
}

String? _baseUrl(String address, AiProtocol protocol) {
  final url = _endpoint(address);
  if (url == null) return null;
  var path = url.path.replaceFirst(RegExp(r'/+$'), '');
  path = path.replaceFirst(switch (protocol) {
    AiProtocol.openAiChat => RegExp(r'/chat/completions$'),
    AiProtocol.openAiResponses => RegExp(r'/responses$'),
    AiProtocol.anthropic => RegExp(r'/(?:v1/messages|messages|v1)$'),
    AiProtocol.gemini => RegExp(r'/v1beta(?:/.*)?$'),
  }, '');
  if (path.isEmpty) {
    path = switch (protocol) {
      AiProtocol.openAiChat => url.host == 'openrouter.ai' ? '/api/v1' : '/v1',
      AiProtocol.openAiResponses => '/v1',
      AiProtocol.anthropic || AiProtocol.gemini => '',
    };
  }
  return url.origin + path;
}
