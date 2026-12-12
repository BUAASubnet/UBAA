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

typedef CampusGrant = ({AiCampus? campus});

Future<CampusGrant?> allowCampus(
  BuildContext context,
  ValueListenable<int> generation,
  AiModelProfile profile,
) {
  AiCampus? campus;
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
                const Text(
                  '助手可只读查询课程、考试、作业、日程时段和空教室。数据不足时会向学校查询。模型服务会收到当前北京时间，可能收到相关时段、课程、考试或作业名称、地点和数据完整性。本机日程标题只在卡片中显示。',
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
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, (campus: campus)),
              child: const Text('允许本轮查询'),
            ),
          ],
        ),
      ),
    ),
  );
}

class AiResultCard extends StatelessWidget {
  const AiResultCard(this.card, {super.key});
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
