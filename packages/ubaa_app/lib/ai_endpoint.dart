import 'src/domain/ai_provider.dart';

export 'src/domain/ai_provider.dart';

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

/// 同一接收方比较：仅更换接口协议而不更换主机/前缀时，仍视为同一接收方。
bool sameAiRecipient(
  String a,
  String b, {
  AiProtocol previous = AiProtocol.openAiChat,
  AiProtocol protocol = AiProtocol.openAiChat,
}) =>
    sameAiEndpoint(a, b, previous: previous, protocol: protocol) ||
    sameAiEndpoint(a, b, protocol: previous) ||
    sameAiEndpoint(a, b, protocol: protocol);

/// 根据用户填写的 URL 线索推断默认协议（其余通用地址默认优先 OpenAI Responses）。
AiProtocol inferAiProtocolHint(String address) {
  final url = _endpoint(address);
  if (url == null) return AiProtocol.openAiResponses;
  final host = url.host.toLowerCase();
  final path = url.path.replaceFirst(RegExp(r'/+$'), '').toLowerCase();
  if (host == 'generativelanguage.googleapis.com' ||
      path == '/v1beta' ||
      path.contains('/v1beta/')) {
    return AiProtocol.gemini;
  }
  if (host == 'api.anthropic.com' ||
      path.endsWith('/anthropic') ||
      path.contains('/anthropic/') ||
      path.endsWith('/v1/messages') ||
      path.endsWith('/messages')) {
    return AiProtocol.anthropic;
  }
  if (path.endsWith('/chat/completions')) {
    return AiProtocol.openAiChat;
  }
  return AiProtocol.openAiResponses;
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
  if (url.scheme != 'https' && url.scheme != 'http') return null;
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
