/// 与 Rust 的 Dialect 对应。配置保存枚举名，自动识别由 Rust 负责。
enum AiDialect {
  auto('自动识别'),
  openAi('OpenAI 兼容'),
  deepSeek('DeepSeek'),
  moonshot('Moonshot / Kimi'),
  openRouter('OpenRouter'),
  ollama('Ollama');

  const AiDialect(this.label);
  final String label;
}

/// 新建配置的填表建议。接收方和密钥要求始终以用户实际填写的地址为准。
enum AiProviderPreset {
  deepSeek(
    'DeepSeek',
    'https://api.deepseek.com',
    AiDialect.deepSeek,
    suggestedModels: ['deepseek-flash', 'deepseek-v4-pro'],
  ),
  dashScope(
    '通义千问 / DashScope（北京）',
    'https://dashscope.aliyuncs.com/compatible-mode/v1',
    AiDialect.openAi,
    suggestedModels: ['qwen-plus', 'qwen4-max'],
    modelListDocumented: false,
  ),
  openAi(
    'OpenAI',
    'https://api.openai.com/v1',
    AiDialect.openAi,
    suggestedModels: ['gpt-5.4-mini', 'gpt-5.4'],
  ),
  openRouter(
    'OpenRouter',
    'https://openrouter.ai/api/v1',
    AiDialect.openRouter,
    suggestedModels: ['openai/gpt-5.4-mini'],
  ),
  siliconFlow(
    '硅基流动',
    'https://api.siliconflow.cn/v1',
    AiDialect.openAi,
    suggestedModels: ['deepseek-ai/DeepSeek-V4-Flash', 'Pro/zai-org/GLM-5.2'],
  ),
  moonshot(
    'Moonshot / Kimi',
    'https://api.moonshot.cn/v1',
    AiDialect.moonshot,
    suggestedModels: ['kimi-k3.1-pro'],
  ),
  ollama(
    'Ollama（本机）',
    'http://localhost:11434/v1',
    AiDialect.ollama,
    suggestedModels: ['gpt-oss:20b'],
  ),
  llamaCpp('llama.cpp（本机）', 'http://127.0.0.1:9931/v1', AiDialect.openAi),
  custom('自定义 OpenAI 兼容服务', '', AiDialect.auto, modelListDocumented: false);

  const AiProviderPreset(
    this.label,
    this.baseUrl,
    this.dialect, {
    this.suggestedModels = const [],
    this.modelListDocumented = true,
  });

  final String label;
  final String baseUrl;
  final AiDialect dialect;

  /// 只作候选。列表为空时可手填或查询服务端返回的模型 ID。
  final List<String> suggestedModels;

  /// 官方文档是否列出 GET /models。未确认的服务仍可按需尝试。
  final bool modelListDocumented;
}
