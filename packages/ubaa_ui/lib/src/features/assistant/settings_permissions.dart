import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/form_page.dart';
import '../../shared/dialogs/scope_boundary.dart';

String _label(AiDataCategory category) =>
    category == AiDataCategory.venues ? '场地预约' : category.label;

String _summary(AiModelProfile draft) {
  final remote = aiTaskSummaries.where(draft.allows).map(_label).join('、');
  final local = aiTaskCategories
      .difference(aiTaskSummaries)
      .where(draft.allows)
      .map(_label)
      .join('、');
  return [
    if (remote.isNotEmpty) '按需发送：$remote',
    if (local.isNotEmpty) '仅在本机：$local',
  ].join('；');
}

String accessSummary(AiModelProfile draft) {
  final categories = _summary(draft);
  return [
    if (categories.isNotEmpty) categories else '未持续授权校园资料',
    draft.automaticRenewal ? '单本自动续借' : '逐笔确认',
  ].join(' · ');
}

const _scopeNotice =
    '助手按需读取你允许的资料。课表、考试、借阅、场地和忙闲可向模型提供必要摘要。'
    '其他资料在本机展示。如需根据结果继续分析，会另行询问是否发送状态和数量。';

const _renewalNotice = '明确委托后，助手可直接续借一本书，会消耗一次续借机会。预约、日程和批量操作仍需确认。';

/// 只编辑本页的选择。回到连接页后，用户可核对最终接收方再保存。
class AiPermissionsPage extends StatefulWidget {
  const AiPermissionsPage({required this.draft, super.key});
  final AiModelProfile draft;

  @override
  State<AiPermissionsPage> createState() => _AiPermissionsPageState();
}

class _AiPermissionsPageState extends State<AiPermissionsPage> {
  late final _categories = {...?widget.draft.permissions?.categories};
  late bool _automatic = widget.draft.automaticRenewal;
  void _finish() => Navigator.pop(
    context,
    AiProfilePermissions(categories: _categories, automatic: _automatic),
  );

  @override
  Widget build(BuildContext context) {
    final draft = widget.draft;
    return UiFormScaffold(
      title: '资料与办理权限',
      primary: FilledButton(onPressed: _finish, child: const Text('完成')),
      children: [
        UiFormSection(
          title: '按需发送资料',
          description: _scopeNotice,
          children: [for (final category in aiTaskSummaries) _item(category)],
        ),
        if (draft.supportsAutomaticRenewal)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('自动续借单本图书'),
            subtitle: const Text('$_renewalNotice 借阅资料需另行授权。'),
            value: _automatic,
            onChanged: (value) => setState(() => _automatic = value),
          )
        else
          const Text('当前模型办理业务前需要逐笔确认。'),
        ExpansionTile(
          title: const Text('仅在本机展示的资料'),
          tilePadding: EdgeInsets.zero,
          children: [
            for (final category in aiTaskCategories.difference(aiTaskSummaries))
              _item(category),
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
  required bool grantingRenewal,
  required bool firstQuestion,
}) async {
  final categories = _summary(draft);
  final details = [
    '提问时，助手会把消息和必要的上下文发送给：\n${draft.baseUrl}',
    if (moved)
      '更换地址后保留本机历史对话，原有权限会重置。保存后可为新地址设置权限。'
    else if (categories.isNotEmpty)
      '$categories。你可以随时逐项关闭。'
    else
      '不持续授权校园资料。',
    if (grantingRenewal) _renewalNotice,
  ];
  return await showDialog<bool>(
        context: context,
        builder: (context) => UiScopeBoundary(
          generation: generation,
          child: AlertDialog(
            scrollable: true,
            title: Text(grantingRenewal ? '允许单本自动续借？' : '确认模型服务'),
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
