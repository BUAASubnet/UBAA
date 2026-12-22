import 'package:ubaa_app/ai_endpoint.dart' show sameAiEndpoint;
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';

/// 展示、保存和试连共用一份映射。
AiModelProfile displayProfile(AiProfile p) => AiModelProfile(
  id: p.id,
  name: p.name,
  baseUrl: p.baseUrl,
  model: p.model,
  consentConfirmed: p.consentConfirmed,
  protocol: p.protocol,
  dialect: p.dialect,
  reasoningEffort: p.reasoningEffort,
  probe: p.probe,
);

AiProfile storedProfile(AiModelProfile profile, String? apiKey) => AiProfile(
  id: profile.id,
  name: profile.name,
  baseUrl: profile.baseUrl,
  model: profile.model,
  apiKey: apiKey ?? '',
  consentConfirmed: profile.consentConfirmed,
  protocol: profile.protocol,
  dialect: profile.dialectSetting,
  reasoningEffort: profile.reasoningEffort,
  probe: profile.probe,
);

String connectionKey(
  AiProfile? saved,
  String address,
  String? apiKey, {
  AiProtocol? protocol,
}) {
  try {
    return AiProfile.resolveKey(saved, address, apiKey, protocol: protocol);
  } on SecureMaterialException {
    throw const AiException('请检查服务地址并为当前服务输入新的 API 密钥');
  }
}

bool testingSavedProfile(AiProfile saved, AiModelProfile test, String key) =>
    saved.protocol == test.protocol &&
    sameAiEndpoint(saved.baseUrl, test.baseUrl, protocol: test.protocol) &&
    saved.model == test.model &&
    saved.apiKey == key &&
    saved.dialect == (test.dialectSetting ?? saved.dialect);
