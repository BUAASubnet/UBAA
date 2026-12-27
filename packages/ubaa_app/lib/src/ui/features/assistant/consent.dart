import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/ai_endpoint.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/dialogs/scope_boundary.dart';
import '../../theme.dart';

Future<bool> confirmAiAccess(
  BuildContext context, {
  required ValueListenable<int> generation,
  required AiModelProfile draft,
}) async {
  final remoteHttp =
      Uri.tryParse(draft.baseUrl.trim())?.scheme == 'http' &&
      aiEndpointRequiresKey(draft.baseUrl);
  return await showDialog<bool>(
        context: context,
        builder: (context) {
          final theme = Theme.of(context);
          final colors = theme.colorScheme;
          return UiScopeBoundary(
            generation: generation,
            child: AlertDialog(
              scrollable: true,
              title: const Text('允许助手使用校园资料'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('模型服务地址：\n${draft.baseUrl}'),
                  if (remoteHttp) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: colors.errorContainer,
                        borderRadius: BorderRadius.circular(
                          UbaaTheme.controlRadius,
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.warning_amber_rounded,
                            size: 18,
                            color: colors.onErrorContainer,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '注意：当前地址使用明文 HTTP，API 密钥和对话内容在网络传输中不会加密，请仅在可信网络环境使用。',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onErrorContainer,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  const Text(
                    '助手可以根据你的问题，按需读取课表、作业、成绩、日程、借阅、预约、财务、宿舍与电表、健康、文件内容及你提供的网页（含北航校内网页正文）等资料，并将当前对话上下文、本机个人记忆和相关历史对话发送给你配置的模型服务。记忆与历史均按账号保存在本机，你可随时查看、修改、删除或清空。\n\n'
                    '若你绑定了校园邮箱并在助手中查询或撰写邮件，相关邮件摘要、正文及附件也会按需发送给你自配的模型服务。邮箱客户端专用密码不会发送给模型。\n\n'
                    '支持联网搜索的模型服务将默认开启联网搜索（可能产生该服务商的搜索费用），你可随时在输入框旁一键关闭。\n\n'
                    '学校登录凭据不会发送给模型。所有学校办理、发信/存草稿与日程修改操作均需你确认。',
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('同意并启用'),
                ),
              ],
            ),
          );
        },
      ) ==
      true;
}
