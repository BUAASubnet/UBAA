import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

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
      const Text('只添加勾选项。确认后会逐项重新核对空档。'),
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
