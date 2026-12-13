part of 'assistant.dart';

// 只在本机比较当前账号已保存的密钥，不向 Bridge 传递其他服务的配置。
void _checkProfileKeys(Iterable<AiProfile> profiles, Iterable<String> values) {
  for (final profile in profiles) {
    final key = profile.apiKey;
    if (key.isNotEmpty &&
        values.any(
          (v) => v.trim() == key || (key.length >= 8 && v.contains(key)),
        )) {
      throw const AiException('内容可能含凭据，请移除密钥、密码或令牌后再试');
    }
  }
}

extension on AccountAssistant {
  void _checkChatInput(String prompt, String? notice) {
    if (sensitiveInput(prompt) || (notice != null && sensitiveInput(notice))) {
      throw const AiException('请删除消息中的凭据。密钥和密码只能在本机设置页填写。');
    }
  }

  Future<void> _checkTitle(String title) async {
    final revision = _revision;
    try {
      _checkProfileKeys(await _store.load(), [title]);
      _check(revision);
    } on SecureMaterialException {
      // 配置损坏不能锁住本机历史，标题仍由 Rust 检查常见凭据格式。
      await _validateOwner(revision);
    }
  }

  Future<AiCapabilities> _probe(AiModelProfile profile, String? apiKey) async {
    final revision = _revision;
    BridgeAiTurn? turn;
    try {
      AiProfile? tested;
      turn = (await _begin(
        test: profile,
        apiKey: apiKey,
        onSavedProbe: (p) => tested = p,
      )).turn;
      final result = await turn.probe();
      await _validateOwner(revision);
      final AiCapabilities report = (
        streaming: result.streaming,
        tools: result.tools,
        streamIssue: result.streamFailure == null
            ? null
            : '普通文本请求成功，但流式请求失败。${probeIssue(result.streamFailure, '请检查服务是否支持流式输出。')}',
        toolIssue: result.tools
            ? null
            : probeIssue(result.toolFailure, '未验证工具调用。请检查模型和服务是否支持工具调用。'),
      );
      if (tested case final saved?) {
        await _access(() => _store.recordProbe(saved, report.record));
      }
      return report;
    } on Object catch (error) {
      throw assistantFailure(error);
    } finally {
      _release(turn);
    }
  }
}
