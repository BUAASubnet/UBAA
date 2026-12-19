import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/scope_boundary.dart';

Future<String?> importNotice(
  BuildContext context,
  ValueListenable<int> generation,
  AiModelProfile profile,
  String initial,
) {
  var text = initial;
  return showDialog<String>(
    context: context,
    builder: (context) => UiScopeBoundary(
      generation: generation,
      child: StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('从通知导入'),
          scrollable: true,
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '接收方：${profile.name}（${Uri.parse(profile.baseUrl).authority}）',
                ),
                const SizedBox(height: 10),
                const Text('仅发送通知原文和当前北京时间，提取一项日程或待办。核对并确认后才会写入。普通对话会保存通知和回执。'),
                const SizedBox(height: 16),
                TextFormField(
                  initialValue: initial,
                  autofocus: true,
                  minLines: 3,
                  maxLines: 7,
                  decoration: const InputDecoration(
                    labelText: '通知原文',
                    hintText: '明天 16:00 到 17:00 在教室开组会',
                  ),
                  onChanged: (v) => update(() => text = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: text.trim().isEmpty
                  ? null
                  : () => Navigator.pop(context, text.trim()),
              child: const Text('提取并核对'),
            ),
          ],
        ),
      ),
    ),
  );
}
