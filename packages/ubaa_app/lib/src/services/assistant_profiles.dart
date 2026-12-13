import 'package:ubaa_domain/ai_endpoint.dart' show sameAiEndpoint;
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';

/// 展示、保存和试连共用一份映射。旧授权只映射回旧字段。
AiModelProfile displayProfile(AiProfile p) => AiModelProfile(
  id: p.id,
  name: p.name,
  baseUrl: p.baseUrl,
  model: p.model,
  fullAccess: p.fullAccess,
  campusAccess: p.campusAccess,
  dialect: p.dialect,
  probe: p.probe,
  permissions: p.permissions,
);

AiProfile storedProfile(AiModelProfile profile, String? apiKey) => AiProfile(
  id: profile.id,
  name: profile.name,
  baseUrl: profile.baseUrl,
  model: profile.model,
  apiKey: apiKey ?? '',
  fullAccess: profile.fullAccess,
  campusAccess: profile.campusAccess,
  dialect: profile.dialectSetting,
  probe: profile.probe,
  permissions: profile.permissions,
);

String connectionKey(AiProfile? saved, String address, String? apiKey) {
  try {
    return AiProfile.resolveKey(saved, address, apiKey);
  } on SecureMaterialException {
    throw const AiException('请检查服务地址并为当前服务输入新的 API 密钥');
  }
}

bool testingSavedProfile(AiProfile saved, AiModelProfile test, String key) =>
    sameAiEndpoint(saved.baseUrl, test.baseUrl) &&
    saved.model == test.model &&
    saved.apiKey == key &&
    saved.dialect == (test.dialectSetting ?? saved.dialect);
