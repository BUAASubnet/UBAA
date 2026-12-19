import 'package:test/test.dart';
import 'package:ubaa_domain/ai_endpoint.dart';

void main() {
  test('各协议只剥离自己的端点，保留代理前缀', () {
    const root = 'https://gateway.example.org';
    for (final (family, base, path) in [
      (AiProtocol.openAiChat, '', '/v1/chat/completions'),
      (AiProtocol.openAiResponses, '', '/v1/responses'),
      (AiProtocol.anthropic, '/proxy', '/proxy/v1/messages'),
      (AiProtocol.anthropic, '/proxy', '/proxy/messages'),
      (
        AiProtocol.gemini,
        '/proxy',
        '/proxy/v1beta/models/demo:generateContent',
      ),
      (AiProtocol.gemini, '', '/v1beta'),
    ]) {
      expect(
        sameAiEndpoint('$root$base', '$root$path/', protocol: family),
        isTrue,
      );
    }
    expect(
      sameAiEndpoint(root, '$root/v1', protocol: AiProtocol.gemini),
      isFalse,
    );
    for (final preset in [
      AiProviderPreset.responses,
      AiProviderPreset.anthropic,
      AiProviderPreset.gemini,
    ]) {
      expect(
        aiProviderPresetFor(preset.baseUrl, protocol: preset.protocol),
        preset,
      );
    }
  });
  if (const bool.fromEnvironment('UBAA_UX_SIM')) {
    test('模拟中继的 HTTP 入口仍限带端口的 IPv4 回环原点', () {
      expect(validAiEndpoint('http://127.0.0.1:3210'), isTrue);
      for (final address in [
        'http://localhost:3210',
        'http://127.0.0.1',
        'http://127.0.0.1:3210/v1',
        'http://127.0.0.1:0',
      ]) {
        expect(validAiEndpoint(address), isFalse, reason: address);
      }
    });
  } else {
    test('本机支持 HTTP 原点、指定端口和兼容路径', () {
      for (final address in [
        'http://localhost',
        'http://LOCALHOST:11434/v1',
        'http://127.0.0.1:8080/v1/',
        'http://127.0.0.1/custom/v1',
      ]) {
        expect(validAiEndpoint(address), isTrue, reason: address);
        expect(aiEndpointRequiresKey(address), isFalse, reason: address);
      }
      expect(
        sameAiEndpoint('http://localhost', 'http://LOCALHOST:80/v1/'),
        isTrue,
      );
      expect(sameAiEndpoint('http://localhost', 'http://127.0.0.1'), isFalse);
    });
  }

  test('拒绝外部明文、近似回环地址、用户信息和非法地址', () {
    for (final address in [
      'http://example.org/v1',
      'http://localhost.example.org/v1',
      'http://127.0.0.1.example.org',
      'http://127.0.0.2',
      'http://127.1',
      'http://[::1]',
      'http://localhost@remote.example.org',
      'http://remote.example.org@localhost',
      'http://%6cocalhost',
      'http://@localhost:11434/v1',
      'https://@example.org',
      'https://user:pass@example.org/v1',
      r'https://example.org\@localhost/v1',
      'https://localhost/v1?',
      'https://example.org/v1?key=value',
      'https://example.org/v1#',
      'https://bad host/v1',
      'http://127.0.0.1:0',
      'https://example.org:65536',
      'https:///v1',
      'file://localhost/v1',
      'localhost:11434',
      '',
    ]) {
      expect(validAiEndpoint(address), isFalse, reason: address);
      expect(aiEndpointRequiresKey(address), isTrue, reason: address);
      expect(sameAiEndpoint(address, address), isFalse, reason: address);
    }
  });

  test('HTTPS 只有两个本机主机可以免密', () {
    expect(aiEndpointRequiresKey('https://localhost:8443/v1'), isFalse);
    expect(aiEndpointRequiresKey('https://127.0.0.1'), isFalse);
    for (final address in [
      'https://example.org',
      'https://localhost.example.org/v1',
      'https://127.0.0.1.example.org',
      'https://[::1]:8080/v1',
    ]) {
      expect(validAiEndpoint(address), isTrue, reason: address);
      expect(aiEndpointRequiresKey(address), isTrue, reason: address);
    }
  });

  test('根路径、默认端口、尾斜杠和完整对话地址按最终服务前缀比较', () {
    expect(
      sameAiEndpoint(' HTTPS://Example.org:443/ ', 'https://example.org/v1/'),
      isTrue,
    );
    expect(
      sameAiEndpoint('https://openrouter.ai', 'https://openrouter.ai/api/v1'),
      isTrue,
    );
    expect(
      sameAiEndpoint(
        'https://example.org/gateway/one/v1/chat/completions/',
        'https://example.org/gateway/one/v1',
      ),
      isTrue,
    );
  });

  test('协议、主机、非默认端口和网关路径不同，不能复用密钥或授权', () {
    const base = 'https://localhost/tenant/v1';
    for (final address in [
      'http://localhost/tenant/v1',
      'https://127.0.0.1/tenant/v1',
      'https://localhost:9443/tenant/v1',
      'https://localhost/Tenant/v1',
      'https://localhost/tenant/v2',
      'https://localhost/tenant',
      'https://localhost',
    ]) {
      expect(sameAiEndpoint(address, base), isFalse, reason: address);
    }
    expect(
      sameAiEndpoint('https://openrouter.ai', 'https://openrouter.ai/v1'),
      isFalse,
    );
  });
}
