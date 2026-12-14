import 'package:flutter/material.dart';
import 'chat_markdown.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

class AiResultCard extends StatelessWidget {
  const AiResultCard(this.card, {this.onSelect, this.onAdjust, super.key});
  final ValueChanged<AiDraftSelection>? onSelect;
  final AiToolCard card;
  final VoidCallback? onAdjust;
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
            if (onSelect != null && card.draftId != null)
              _DraftChoices(card, onSelect!, key: ValueKey(card.draftId))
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
            if (onAdjust != null && card.draftId != null)
              TextButton(onPressed: onAdjust, child: const Text('调整草稿')),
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

class _DraftChoices extends StatefulWidget {
  const _DraftChoices(this.card, this.submit, {super.key});
  final AiToolCard card;
  final ValueChanged<AiDraftSelection> submit;
  @override
  State<_DraftChoices> createState() => _DraftChoicesState();
}

class _DraftChoicesState extends State<_DraftChoices> {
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
      const Text('只添加勾选项。也可以直接发消息调整时间或内容。'),
      const SizedBox(height: 8),
      FilledButton.tonal(
        onPressed: selected.isEmpty
            ? null
            : () => widget.submit((
                cardId: widget.card.draftId!,
                itemRefs: [
                  for (final index in selected.toList()..sort())
                    widget.card.itemRefs[index - 1],
                ],
                numbers: selected.toList()..sort(),
              )),
        child: Text('加入日程（${selected.length}）'),
      ),
    ],
  );
}
