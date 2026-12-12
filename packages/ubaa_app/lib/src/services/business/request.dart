import 'package:ubaa_domain/ubaa_domain.dart';

// 单笔办理只需描述操作。遇到粘贴的身份信息、路径、链接或密钥时，留在本机重新输入。
final _localParameters = RegExp(
  r'学号|身份证|(?:姓名|电话|手机|邮箱|地址)\s*[：:=]|\d{7,}|@|'
  r'\\|(?<!\d)/|/(?!\d)|提取码|访问码|密码|口令|验证码|(?:password|token|pwd)\s*[:=]|'
  r'[\w\u4e00-\u9fff]\.[a-z][a-z0-9]{0,11}\b',
  caseSensitive: false,
);

/// 在打开模型前拒绝混入历史授权、日程、记忆或资料读取的办理请求。
AiBusinessInteraction? businessRequest(
  AiTurnTools? tools,
  String prompt,
  String? conversationId,
  int? authorizedRevision,
) {
  if (RegExp(
    r'(?:api[ _-]?key|密钥|凭据|口令|密码|验证码|password|token|pwd)\s*[:：=]\s*\S+|\bsk-[a-z0-9_-]{16,}',
    caseSensitive: false,
  ).hasMatch(prompt)) {
    throw const AiException('请删除消息中的凭据。密钥和密码只能在本机设置页填写。');
  }
  final interaction = tools?.business;
  if (tools == null || interaction == null) return null;
  if (conversationId != null ||
      authorizedRevision != null ||
      tools.agenda != null ||
      tools.onBusiness != null ||
      tools.readOnly ||
      tools.notice != null ||
      tools.record != null ||
      tools.campusQuery ||
      tools.campus != null ||
      tools.recall != null ||
      tools.decide != null) {
    throw const AiException('请单独发起一笔业务');
  }
  if (_localParameters.hasMatch(prompt)) {
    throw const AiException('请只描述要办的事。个人信息、文件、链接和提取码请在本机办理页选择或填写。');
  }
  return interaction;
}
