import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/form_page.dart';
import '../../shared/dialogs/scope_boundary.dart';

String _label(AiDataCategory category) =>
    category == AiDataCategory.venues ? '场地预约' : category.label;

String _summary(AiModelProfile draft) {
  final routineCount = aiRoutineDataCategories.where(draft.allows).length;
  final sensitive = aiSensitiveDataCategories
      .where(draft.allows)
      .map(_label)
      .join('、');
  final routineText = routineCount == 0
      ? null
      : routineCount == aiRoutineDataCategories.length
      ? '全部日常校园资料（$routineCount 项）'
      : '日常校园资料：${aiRoutineDataCategories.where(draft.allows).map(_label).join('、')}';
  return [
    ?routineText,
    if (sensitive.isNotEmpty) '敏感个人资料：$sensitive',
  ].join('；');
}

String accessSummary(AiModelProfile draft) {
  final categories = _summary(draft);
  return [
    if (categories.isNotEmpty) categories else '未持续授权校园资料',
    '所有写入逐笔确认',
  ].join(' · ');
}

const _routineNotice =
    '首次启用默认勾选，可随时逐项关闭。仅在当前任务需要时读取，并以脱敏后的必要业务事实提供给模型，不含密码、令牌、Cookie、学号或手机号。所有写操作均经本机核实后由你逐笔确认。';

const _sensitiveNotice =
    '默认关闭。开启后仅在相关任务需要时按需提供脱敏摘要；未开启时将在对话中单独询问“仅本次”“始终允许”或“不允许”。';

/// 只编辑本页的选择。回到连接页后，用户可核对最终接收方再保存。
class AiPermissionsPage extends StatefulWidget {
  const AiPermissionsPage({required this.draft, super.key});
  final AiModelProfile draft;

  @override
  State<AiPermissionsPage> createState() => _AiPermissionsPageState();
}

class _AiPermissionsPageState extends State<AiPermissionsPage> {
  late final _categories = {...?widget.draft.permissions?.categories};

  void _finish() =>
      Navigator.pop(context, AiProfilePermissions(categories: _categories));

  @override
  Widget build(BuildContext context) {
    return UiFormScaffold(
      title: '资料与办理权限',
      primary: FilledButton(onPressed: _finish, child: const Text('完成')),
      children: [
        UiFormSection(
          title: '日常校园资料',
          description: _routineNotice,
          children: [
            for (final category in aiRoutineDataCategories) _item(category),
          ],
        ),
        UiFormSection(
          title: '敏感个人资料',
          description: _sensitiveNotice,
          children: [
            for (final category in aiSensitiveDataCategories) _item(category),
            for (final category in aiDetailCategories) _item(category),
          ],
        ),
      ],
    );
  }

  Widget _item(AiDataCategory category) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    value: _categories.contains(category),
    title: Text(_label(category)),
    onChanged: (allow) => setState(() {
      if (allow) {
        _categories.add(category);
      } else {
        _categories.remove(category);
      }
    }),
  );
}

Future<bool> confirmAiAccess(
  BuildContext context, {
  required ValueListenable<int> generation,
  required AiModelProfile draft,
  required bool moved,
  required bool firstQuestion,
}) async {
  final categories = _summary(draft);
  final details = [
    '提问时，助手会把消息和必要的上下文发送给：\n${draft.baseUrl}',
    if (moved)
      '更换地址后保留本机历史对话，原有权限会重置。保存后可为新地址设置权限。'
    else if (categories.isNotEmpty)
      '$categories。你可以随时逐项关闭，所有业务写入均需本机核实并由你逐笔确认。'
    else
      '不持续授权校园资料。所有业务写入均需本机核实并由你逐笔确认。',
  ];
  return await showDialog<bool>(
        context: context,
        builder: (context) => UiScopeBoundary(
          generation: generation,
          child: AlertDialog(
            scrollable: true,
            title: const Text('确认模型服务'),
            content: Text(details.join('\n\n')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(firstQuestion ? '同意并进入聊天' : '同意并保存'),
              ),
            ],
          ),
        ),
      ) ==
      true;
}
