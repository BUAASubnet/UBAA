part of 'view.dart';

String _statusLabel(FinancePrivateReimbursement entry) =>
    switch (entry.status) {
      FinanceReimbursementStatus.success => '成功',
      FinanceReimbursementStatus.failed => '失败',
      FinanceReimbursementStatus.unknown =>
        entry.statusText == null ? '状态未知' : '状态未知（${entry.statusText}）',
    };

/// 财务时间流中的一条记录；收入与报销款对私保持各自的金额语义。
final class _FinanceStreamEntry {
  const _FinanceStreamEntry.income(FinanceIncome this.income)
    : reimbursement = null;
  const _FinanceStreamEntry.reimbursement(
    FinancePrivateReimbursement this.reimbursement,
  ) : income = null;

  final FinanceIncome? income;
  final FinancePrivateReimbursement? reimbursement;

  String get id => income?.id ?? reimbursement!.id;
  String get date =>
      (income?.recordedDate ?? reimbursement?.voucherDate ?? '').trim();

  bool matches(String keyword) {
    if (keyword.isEmpty) return true;
    final values = income != null
        ? <String?>[
            income!.project,
            income!.description,
            income!.department,
            income!.projectCode,
            income!.projectName,
            income!.id,
          ]
        : <String?>[
            reimbursement!.voucherNumber,
            reimbursement!.entryNumber,
            reimbursement!.summary,
            reimbursement!.counterparty,
            reimbursement!.counterpartyBank,
            _statusLabel(reimbursement!),
          ];
    return values.any(
      (value) => value?.toLowerCase().contains(keyword) ?? false,
    );
  }
}

/// 一个所属年月下的记录；所属年月缺失时归入“其他”，只在“全部”中显示。
final class _FinanceGroup {
  const _FinanceGroup(this.year, this.month, this.entries);
  final String year;
  final int month;
  final List<_FinanceStreamEntry> entries;

  bool get known => year.isNotEmpty;

  _FinanceGroup where(String keyword) => keyword.isEmpty
      ? this
      : _FinanceGroup(year, month, [
          for (final e in entries)
            if (e.matches(keyword)) e,
        ]);
}

/// 按财务系统的所属年月分组，组内按录入日期倒序；上游返回顺序不作保证。
final class _FinancePeriods {
  const _FinancePeriods(this.groups, this.years);
  final List<_FinanceGroup> groups;
  final List<String> years;

  /// 优先使用所属年月，缺失或无效时退回录入日期的年月。
  static (int, int)? periodOf(FinanceIncome e) {
    final year = int.tryParse(e.year?.trim() ?? '');
    final month = int.tryParse(e.month?.trim() ?? '');
    if (year != null && month != null && month >= 1 && month <= 12) {
      return (year, month);
    }
    final date = _parseDate(e.recordedDate);
    return date == null ? null : (date.year, date.month);
  }

  static (int, int)? periodOfEntry(_FinanceStreamEntry entry) {
    if (entry.income case final income?) return periodOf(income);
    final date = _parseDate(entry.reimbursement?.voucherDate);
    return date == null ? null : (date.year, date.month);
  }

  static _FinancePeriods of(List<_FinanceStreamEntry> entries) {
    final buckets = <(int, int), List<_FinanceStreamEntry>>{};
    final other = <_FinanceStreamEntry>[];
    for (final e in entries) {
      final period = periodOfEntry(e);
      if (period == null) {
        other.add(e);
      } else {
        (buckets[period] ??= []).add(e);
      }
    }
    int byDate(_FinanceStreamEntry a, _FinanceStreamEntry b) {
      final aDate = _parseDate(a.date);
      final bDate = _parseDate(b.date);
      if (aDate != null && bDate != null) {
        final cmp = bDate.compareTo(aDate);
        if (cmp != 0) return cmp;
      } else {
        final date = b.date.compareTo(a.date);
        if (date != 0) return date;
      }
      return a.id.compareTo(b.id);
    }

    final keys = buckets.keys.toList()
      ..sort((a, b) => a.$1 != b.$1 ? b.$1 - a.$1 : b.$2 - a.$2);
    final groups = [
      for (final key in keys)
        _FinanceGroup('${key.$1}', key.$2, buckets[key]!..sort(byDate)),
      if (other.isNotEmpty) _FinanceGroup('', 0, other..sort(byDate)),
    ];
    final years = <String>[
      for (final key in keys) '${key.$1}',
    ].toSet().toList();
    return _FinancePeriods(groups, years);
  }
}

/// 汇总卡与月份小计只累计成功且金额已知的报销。
final class _FinanceTotals {
  _FinanceTotals(List<_FinanceStreamEntry> entries) {
    for (final item in entries) {
      if (item.income case final income?) {
        incomeCount++;
        gross += income.amountCents ?? 0;
        tax += income.taxCents ?? 0;
        paid += income.paidCents ?? 0;
        if (income.paidCents == null) missingPaid++;
        continue;
      }
      final entry = item.reimbursement!;
      switch (entry.status) {
        case FinanceReimbursementStatus.success:
          succeeded++;
          if (entry.balanceCents case final amount?) {
            reimbursementTotal = (reimbursementTotal ?? 0) + amount;
          } else {
            missingAmount++;
          }
        case FinanceReimbursementStatus.failed:
          failed++;
        case FinanceReimbursementStatus.unknown:
          unknown++;
      }
    }
  }

  int incomeCount = 0, gross = 0, tax = 0, paid = 0, missingPaid = 0;
  int succeeded = 0, failed = 0, unknown = 0, missingAmount = 0;
  int? reimbursementTotal;
  int get reimbursementCount => succeeded + failed + unknown;

  String? get incompleteNote {
    final parts = [
      if (unknown > 0) '$unknown 笔状态未知',
      if (missingAmount > 0) '$missingAmount 笔缺少金额',
    ];
    return parts.isEmpty ? null : '报销中${parts.join('、')}，未计入合计';
  }
}

class _FinanceSummary extends StatelessWidget {
  const _FinanceSummary({required this.scopePrefix, required this.entries});
  final String scopePrefix;
  final List<_FinanceStreamEntry> entries;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final onCard = scheme.onPrimaryContainer;
    final secondaryStyle = theme.textTheme.bodySmall?.copyWith(
      color: onCard.withValues(alpha: 0.82),
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final totals = _FinanceTotals(entries);
    final reimbursementPrimary = totals.incomeCount == 0;
    final title = reimbursementPrimary ? '报销合计' : '实发合计';
    final amount = reimbursementPrimary
        ? totals.reimbursementTotal
        : totals.paid;
    return Card(
      margin: EdgeInsets.zero,
      color: scheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  reimbursementPrimary
                      ? Icons.receipt_long_outlined
                      : Icons.account_balance_wallet_outlined,
                  size: 18,
                  color: onCard,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '$scopePrefix$title',
                    style: theme.textTheme.bodyMedium?.copyWith(color: onCard),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                financeYuan(amount),
                maxLines: 1,
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                  color: onCard,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(height: 6),
            if (reimbursementPrimary)
              Text(
                [
                  if (totals.failed == 0 && totals.unknown == 0)
                    '报销 ${totals.reimbursementCount} 笔'
                  else
                    '成功 ${totals.succeeded} 笔',
                  if (totals.failed > 0) '失败 ${totals.failed} 笔（未计入）',
                  '不计入学生收入',
                ].join('  '),
                style: secondaryStyle,
              )
            else
              Table(
                columnWidths: const {
                  0: IntrinsicColumnWidth(),
                  1: FixedColumnWidth(12),
                  2: FlexColumnWidth(),
                },
                defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  TableRow(
                    children: [
                      Text('收入 ${totals.incomeCount} 笔', style: secondaryStyle),
                      const SizedBox.shrink(),
                      Wrap(
                        spacing: 10,
                        runSpacing: 2,
                        children: [
                          Text(
                            '应发 ${financeYuan(totals.gross)}',
                            style: secondaryStyle,
                          ),
                          if (totals.tax != 0)
                            Text(
                              '扣税 ${financeYuan(totals.tax)}',
                              style: secondaryStyle,
                            ),
                        ],
                      ),
                    ],
                  ),
                  if (totals.reimbursementCount > 0)
                    TableRow(
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '报销 ${totals.reimbursementCount} 笔',
                            style: secondaryStyle,
                          ),
                        ),
                        const SizedBox.shrink(),
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Wrap(
                            spacing: 10,
                            runSpacing: 2,
                            children: [
                              Text(
                                '合计 ${financeYuan(totals.reimbursementTotal)}',
                                style: secondaryStyle,
                              ),
                              if (totals.failed > 0)
                                Text(
                                  '失败 ${totals.failed} 笔',
                                  style: secondaryStyle,
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            if (totals.incompleteNote case final note?) ...[
              const SizedBox(height: 4),
              Text(note, style: secondaryStyle),
            ],
            if (totals.missingPaid > 0) ...[
              const SizedBox(height: 4),
              Text(
                '其中 ${totals.missingPaid} 笔未提供实发金额，未计入合计',
                style: secondaryStyle,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 月份标题带当月独立口径小计，记录在同一张卡片内以分隔线排列。
class _FinanceMonth extends StatelessWidget {
  const _FinanceMonth({
    super.key,
    required this.group,
    required this.showYear,
    required this.onOpen,
  });
  final _FinanceGroup group;
  final bool showYear;
  final ValueChanged<_FinanceStreamEntry> onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final totals = _FinanceTotals(group.entries);
    final subtotals = <String>[
      if (totals.incomeCount > 0) '实发 ${financeYuan(totals.paid)}',
      if (totals.reimbursementCount > 0)
        if (totals.failed == totals.reimbursementCount)
          '报销失败 ${totals.failed} 笔'
        else
          '报销 ${financeYuan(totals.reimbursementTotal)}',
    ];
    final title = !group.known
        ? '其他'
        : showYear
        ? '${group.year}年${group.month}月'
        : '${group.month}月';
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text(
                  subtotals.join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (totals.incompleteNote case final note?)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
              child: Text(note, style: theme.textTheme.bodySmall),
            ),
          Card.outlined(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final (i, entry) in group.entries.indexed) ...[
                  if (i > 0) const Divider(height: 1, indent: 16),
                  _FinanceStreamRow(entry: entry, onTap: () => onOpen(entry)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FinanceStreamRow extends StatelessWidget {
  const _FinanceStreamRow({required this.entry, required this.onTap});
  final _FinanceStreamEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final income = entry.income;
    if (income != null) return _FinanceRow(entry: income, onTap: onTap);
    return _PrivateReimbursementRow(entry: entry.reimbursement!, onTap: onTap);
  }
}

class _FinanceRow extends StatelessWidget {
  const _FinanceRow({required this.entry, required this.onTap});
  final FinanceIncome entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final subtitle = _subtitle(entry);
    final date = _parseDate(entry.recordedDate);
    final meta = _rowMeta(entry, date);
    final tax = entry.taxCents;
    return Semantics(
      button: true,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _title(entry),
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(subtitle, style: theme.textTheme.bodyMedium),
                    ],
                    if (meta != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: secondary,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    financeYuan(entry.paidCents),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (tax != null && tax != 0) ...[
                    const SizedBox(height: 2),
                    Text('扣税 ${financeYuan(tax)}', style: secondary),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _privateTitle(FinancePrivateReimbursement entry) =>
    uiNonBlank(entry.summary) ?? uiNonBlank(entry.voucherNumber) ?? '报销款对私记录';

class _PrivateReimbursementRow extends StatelessWidget {
  const _PrivateReimbursementRow({required this.entry, required this.onTap});
  final FinancePrivateReimbursement entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final failed = entry.status == FinanceReimbursementStatus.failed;
    final title = _privateTitle(entry);
    final date = _parseDate(entry.voucherDate);
    return Semantics(
      button: true,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const UiTag('报销'),
                        if (entry.status != FinanceReimbursementStatus.success)
                          UiTag(
                            _statusLabel(entry),
                            tone: failed ? UiTagTone.error : UiTagTone.warning,
                          ),
                        if (date != null)
                          Text(
                            uiDay(date, now: uiCampusNow()),
                            style: secondary,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Text(
                financeYuan(entry.balanceCents),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                  color: failed ? scheme.error : null,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 详情顶部的金额展示，与列表右侧同一口径。
class _FinanceHeadline extends StatelessWidget {
  const _FinanceHeadline({required this.label, required this.cents});
  final String label;
  final int? cents;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          financeYuan(cents),
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}
