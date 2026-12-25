import 'package:flutter/material.dart';
import 'chat_markdown.dart';
import 'package:ubaa_app/domain.dart';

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
            Row(
              children: [
                Expanded(
                  child: Text(card.title, style: theme.textTheme.titleMedium),
                ),
                ChatCopy(
                  '卡片摘要',
                  () => [
                    card.title,
                    ...card.coverage,
                    for (final row in card.rows) '${row.title} · ${row.timing}',
                  ].join('\n'),
                ),
              ],
            ),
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
