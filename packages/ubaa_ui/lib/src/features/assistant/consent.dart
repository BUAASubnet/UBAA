import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/scope_boundary.dart';

Future<bool> confirmAiAccess(
  BuildContext context, {
  required ValueListenable<int> generation,
  required AiModelProfile draft,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => UiScopeBoundary(
        generation: generation,
        child: AlertDialog(
          scrollable: true,
          title: const Text('允许助手使用校园资料'),
          content: Text(
            '模型服务地址：\n${draft.baseUrl}\n\n'
            '助手可以根据你的问题，按需读取课表、作业、成绩、日程、借阅、预约、财务、健康及文件内容等资料，并将当前对话上下文和完成任务所需的信息发送给你配置的模型服务。普通对话默认开启个人记忆，相关内容会按需发送给模型。记忆按账号使用 AES-256-GCM 在本机加密保存。对话中保存或删除记忆需逐次确认。你可随时在“个人记忆”中关闭或清空。临时对话不读写记忆。\n\n'
            '密码、登录凭据等信息不会发送给模型。所有实际办理与修改操作均需你确认。',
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
      ),
    ) ==
    true;
