import 'package:test/test.dart';
import 'package:ubaa_app/ai_endpoint.dart';

void main() {
  test('已有配置可以按持久化名称还原方言', () {
    expect(
      AiDialect.values.map((dialect) => dialect.name),
      containsAll([
        'auto',
        'openAi',
        'deepSeek',
        'moonshot',
        'openRouter',
        'ollama',
      ]),
    );
  });

  test('按规范化后的服务地址识别预设，保留服务商专用路径和方言', () {
    const endpoints = {
      'https://dashscope.aliyuncs.com/compatible-mode/v1': (
        AiProviderPreset.dashScope,
        AiDialect.openAi,
      ),
      'https://api.openai.com/v1': (AiProviderPreset.openAi, AiDialect.openAi),
      'https://openrouter.ai/api/v1': (
        AiProviderPreset.openRouter,
        AiDialect.openRouter,
      ),
      'https://api.siliconflow.cn/v1': (
        AiProviderPreset.siliconFlow,
        AiDialect.openAi,
      ),
      'https://api.moonshot.cn/v1': (
        AiProviderPreset.moonshot,
        AiDialect.moonshot,
      ),
    };
    for (final MapEntry(key: url, value: (preset, dialect))
        in endpoints.entries) {
      expect(aiProviderPresetFor('$url/chat/completions/'), preset);
      expect(preset.dialect, dialect);
      expect(aiEndpointRequiresKey(preset.baseUrl), isTrue);
      expect(preset.suggestedModels, isNotEmpty);
    }
    expect(
      aiProviderPresetFor('https://OPENROUTER.AI:443'),
      AiProviderPreset.openRouter,
    );
    expect(
      AiProviderPreset.openRouter.suggestedModels.first,
      startsWith('openai/'),
    );
    expect(
      AiProviderPreset.siliconFlow.suggestedModels,
      contains('deepseek-ai/DeepSeek-V4-Flash'),
    );
  });

  test('DeepSeek 预设使用 Responses 并保留推荐模型', () {
    const preset = AiProviderPreset.deepSeek;
    expect(preset.protocol, AiProtocol.openAiResponses);
    expect(preset.dialect, AiDialect.deepSeek);
    expect(aiEndpointRequiresKey(preset.baseUrl), isTrue);
    expect(
      aiProviderPresetFor(
        'https://api.deepseek.com/v1/responses/',
        protocol: AiProtocol.openAiResponses,
      ),
      preset,
    );
    expect(preset.suggestedModels, ['deepseek-flash', 'deepseek-v4-pro']);
  });

  test('模型发现只标注文档有依据的服务，仍可手填', () {
    expect(
      AiProviderPreset.values.where((preset) => !preset.modelListDocumented),
      unorderedEquals([AiProviderPreset.dashScope, AiProviderPreset.custom]),
    );
    expect(AiProviderPreset.llamaCpp.suggestedModels, isEmpty);
    expect(AiProviderPreset.custom.suggestedModels, isEmpty);
  });

  test('本地预设使用各自默认端口和方言，允许不提供密钥', () {
    expect(
      aiProviderPresetFor('http://localhost:11434'),
      AiProviderPreset.ollama,
    );
    expect(
      aiProviderPresetFor('http://127.0.0.1:9931/v1'),
      AiProviderPreset.llamaCpp,
    );
    expect(AiProviderPreset.ollama.dialect, AiDialect.ollama);
    expect(AiProviderPreset.llamaCpp.dialect, AiDialect.openAi);
    for (final preset in [AiProviderPreset.ollama, AiProviderPreset.llamaCpp]) {
      expect(aiEndpointRequiresKey(preset.baseUrl), isFalse);
    }
  });

  test('转发网关和无效地址不会套用服务商预设', () {
    for (final address in [
      'https://openrouter.ai/v1',
      'https://api.openai.com.example.org/v1',
      'https://user@api.moonshot.cn/v1',
      'https://gateway.example.org/v1',
      '',
    ]) {
      expect(
        aiProviderPresetFor(address),
        AiProviderPreset.custom,
        reason: address,
      );
    }
    expect(
      aiProviderPresetFor(
        'https://api.deepseek.com/tenant/v1',
        protocol: AiProtocol.openAiResponses,
      ),
      AiProviderPreset.custom,
    );
    expect(AiProviderPreset.custom.baseUrl, isEmpty);
    expect(AiProviderPreset.custom.dialect, AiDialect.auto);
  });
}
