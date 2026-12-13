import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/scope_boundary.dart';

extension CampusName on AiCampus {
  String get label => switch (this) {
    AiCampus.xueyuanlu => '学院路',
    AiCampus.shahe => '沙河',
    AiCampus.hangzhou => '杭州',
  };
}

typedef CampusGrant = ({AiCampus? campus, AiRecordSelection? record});

Future<CampusGrant?> allowCampus(
  BuildContext context,
  ValueListenable<int> generation,
  AiModelProfile profile, {
  bool campusOnly = false,
  bool chooseCampus = false,
}) {
  AiCampus? campus;
  AiReadTopic? topic;
  String filter = '', term = '';
  int page = 1;
  return showDialog<CampusGrant>(
    context: context,
    builder: (context) => UiScopeBoundary(
      generation: generation,
      child: StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('本轮允许查询校园信息？'),
          scrollable: true,
          content: SizedBox(
            width: 420,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '接收方：${profile.name}（${Uri.parse(profile.baseUrl).authority}）',
                ),
                const SizedBox(height: 12),
                if (!campusOnly)
                  _TopicPicker(
                    topic,
                    (value) => update(() {
                      topic = value;
                      filter = '';
                      term = '';
                      page = 1;
                    }),
                  ),
                if (topic case final selected?) ...[
                  _ReadOptions(
                    key: ValueKey(selected),
                    topic: selected,
                    page: page,
                    onTerm: (text) => term = text.trim(),
                    onFilter: (text) => filter = text.trim(),
                    onPage: (number) => update(() => page = number),
                  ),
                  TextButton(
                    onPressed: () => update(() => topic = null),
                    child: const Text('改查日程与空教室'),
                  ),
                ] else ...[
                  const Text(
                    '助手可只读查询课程、考试、作业、日程时段和空教室。数据不足时会向学校查询。模型服务会收到当前北京时间，可能收到相关时段、课程、考试或作业名称、地点和数据完整性。本机日程标题只在卡片中显示。助手会按账号校区决定是否计入北京研讨室预约。模型能看到冲突数、可用时段和复习所需的考试时间。具体冲突时段只在本机显示，不发送预约详情。\n\n查询许可不等于写入授权。只问建议不会添加日程。你选中建议加入日程或明确委托排期时，「逐条确认」会逐项询问，「全部权限」可在条件充分时直接写入。',
                  ),
                  const SizedBox(height: 16),
                  const Text('查空教室时请选择校区'),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final value in AiCampus.values)
                        ChoiceChip(
                          label: Text(value.label),
                          selected: campus == value,
                          onSelected: (on) =>
                              update(() => campus = on ? value : null),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: chooseCampus && campus == null
                  ? null
                  : () => Navigator.pop(context, (
                      campus: topic == null ? campus : null,
                      record: topic == null
                          ? null
                          : AiRecordSelection(
                              topic!,
                              filter: filter,
                              page: page,
                              term: term,
                            ),
                    )),
              child: const Text('允许本轮查询'),
            ),
          ],
        ),
      ),
    ),
  );
}

class _TopicPicker extends StatelessWidget {
  const _TopicPicker(this.topic, this.onChanged);
  final AiReadTopic? topic;
  final ValueChanged<AiReadTopic?> onChanged;
  @override
  Widget build(BuildContext context) => DropdownButton<AiReadTopic>(
    hint: const Text('选择本机资料'),
    value: topic,
    isExpanded: true,
    items: [
      for (final t in AiReadTopic.values)
        DropdownMenuItem(value: t, child: Text(t.label)),
    ],
    onChanged: onChanged,
  );
}

class _ReadOptions extends StatelessWidget {
  const _ReadOptions({
    super.key,
    required this.topic,
    required this.page,
    required this.onFilter,
    required this.onTerm,
    required this.onPage,
  });
  final AiReadTopic topic;
  final int page;
  final ValueChanged<String> onFilter, onTerm;
  final ValueChanged<int> onPage;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text(
        '本轮只读所选资料，必要时向学校查询。详情和筛选条件只在本机显示。模型服务照常接收聊天内容，工具调用后只收到查询状态。请勿在消息中输入学号、密码或其他隐私。',
      ),
      if (topic == AiReadTopic.grades)
        TextField(
          autocorrect: false,
          enableSuggestions: false,
          maxLength: 64,
          decoration: const InputDecoration(
            labelText: '学期名称或代码（可选）',
            helperText: '留空查本科当前学期或研究生总览',
          ),
          onChanged: onTerm,
        ),
      if (topic.hint case final hint?)
        TextField(
          autocorrect: false,
          enableSuggestions: false,
          maxLength: 100,
          decoration: InputDecoration(
            labelText: '本机筛选（可选）',
            hintText: hint,
            helperText: '多个关键词用空格分开',
          ),
          onChanged: onFilter,
        ),
      if (topic.feature == FeatureId.judge || topic == AiReadTopic.spoc)
        const Text('唯一匹配时才读取详情。留空先看作业列表。'),
      if (topic.paged)
        Row(
          children: [
            IconButton(
              tooltip: '上一页',
              onPressed: page == 1 ? null : () => onPage(page - 1),
              icon: const Icon(Icons.chevron_left),
            ),
            Text('第 $page 页'),
            IconButton(
              tooltip: '下一页',
              onPressed: () => onPage(page + 1),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
    ],
  );
}

class AiResultCard extends StatelessWidget {
  const AiResultCard(this.card, {this.onSelect, super.key});
  final ValueChanged<AiStudySelection>? onSelect;
  final AiToolCard card;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card.outlined(
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(card.title, style: theme.textTheme.titleMedium),
            if (card.range.isNotEmpty)
              Text(card.range, style: theme.textTheme.bodySmall),
            if (onSelect != null && card.studyId != null)
              _StudyChoices(card, onSelect!, key: ValueKey(card.studyId))
            else
              for (final row in card.rows) ...[
                const Divider(height: 20),
                Text(
                  [if (row.source != null) row.source!, row.title].join(' · '),
                  style: theme.textTheme.labelLarge,
                ),
                Text(
                  [
                    row.timing,
                    if (row.location?.isNotEmpty == true) row.location!,
                  ].join(' · '),
                ),
              ],
            if (card.rows.isEmpty && card.note == null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(card.unknown ? '数据不足，无法确定结果。' : '所查范围内没有匹配项。'),
              ),
            if (card.note case final note?)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(note),
              ),
            if (card.coverage.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  card.coverage.join(' · '),
                  style: theme.textTheme.bodySmall,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _StudyChoices extends StatefulWidget {
  const _StudyChoices(this.card, this.submit, {super.key});
  final AiToolCard card;
  final ValueChanged<AiStudySelection> submit;
  @override
  State<_StudyChoices> createState() => _StudyChoicesState();
}

class _StudyChoicesState extends State<_StudyChoices> {
  final selected = <int>{};
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (index, row) in widget.card.rows.indexed)
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(row.title),
          subtitle: Text(row.timing),
          value: selected.contains(index + 1),
          onChanged: (on) => setState(() {
            if (on == true) {
              selected.add(index + 1);
            } else {
              selected.remove(index + 1);
            }
          }),
        ),
      const Text('选择后将重新核对空档。逐条确认时可逐项拒绝，全部权限会直接添加所选时段。'),
      const SizedBox(height: 8),
      FilledButton.tonal(
        onPressed: selected.isEmpty
            ? null
            : () => widget.submit((
                cardId: widget.card.studyId!,
                numbers: selected.toList()..sort(),
              )),
        child: Text('加入日程（${selected.length}）'),
      ),
    ],
  );
}
