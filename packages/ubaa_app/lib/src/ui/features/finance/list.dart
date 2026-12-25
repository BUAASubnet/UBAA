part of 'view.dart';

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
            reimbursement!.id,
            reimbursement!.voucherNumber,
            reimbursement!.summary,
            reimbursement!.counterparty,
            reimbursement!.counterpartyBank,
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

int _sum(Iterable<int?> values) =>
    values.fold(0, (total, value) => total + (value ?? 0));

/// 当前范围的实发合计，次要行列出笔数、应发与扣税。
class _FinanceSummary extends StatelessWidget {
  const _FinanceSummary({required this.label, required this.entries});
  final String label;
  final List<_FinanceStreamEntry> entries;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final incomes = entries
        .map((entry) => entry.income)
        .whereType<FinanceIncome>()
        .toList();
    final privateCount = entries.length - incomes.length;
    final tax = _sum(incomes.map((e) => e.taxCents));
    final missing = incomes.where((e) => e.paidCents == null).length;
    final details = [
      '收入 ${incomes.length} 笔',
      '应发 ${financeYuan(_sum(incomes.map((e) => e.amountCents)))}',
      if (tax != 0) '扣税 ${financeYuan(tax)}',
      if (privateCount > 0) '报销款对私 $privateCount 笔（余额不计入）',
    ];
    final onCard = scheme.onPrimaryContainer;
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
                  Icons.account_balance_wallet_outlined,
                  size: 18,
                  color: onCard,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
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
                financeYuan(_sum(incomes.map((e) => e.paidCents))),
                maxLines: 1,
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                  color: onCard,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              details.join(' · '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: onCard.withValues(alpha: 0.8),
              ),
            ),
            if (missing > 0) ...[
              const SizedBox(height: 2),
              Text(
                '其中 $missing 笔未提供实发金额，未计入合计',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: onCard.withValues(alpha: 0.8),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 月份标题带当月实发小计，记录在同一张卡片内以分隔线排列。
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
    final incomes = group.entries
        .map((entry) => entry.income)
        .whereType<FinanceIncome>()
        .toList();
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
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (incomes.isNotEmpty)
                  Text(
                    '实发 ${financeYuan(_sum(incomes.map((e) => e.paidCents)))}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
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
    final title = _privateTitle(entry);
    final date = _parseDate(entry.voucherDate);
    final voucher = uiNonBlank(entry.voucherNumber);
    final counterparty = [
      ?uiNonBlank(entry.counterparty),
      ?uiNonBlank(entry.counterpartyBank),
    ];
    final meta = [
      '报销款对私',
      if (date != null) '${uiDay(date, now: uiCampusNow())}凭证',
      if (voucher != null && voucher != title) voucher,
    ];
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
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (counterparty.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        counterparty.join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ],
                    const SizedBox(height: 2),
                    Text(
                      meta.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: secondary,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text('余额', style: secondary),
                  const SizedBox(height: 2),
                  Text(
                    financeYuan(entry.balanceCents),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 详情顶部的实发金额，与列表右侧同一口径。
class _FinanceHeadline extends StatelessWidget {
  const _FinanceHeadline({required this.entry});
  final FinanceIncome entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '实发',
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            financeYuan(entry.paidCents),
            maxLines: 1,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w500,
              color: theme.colorScheme.primary,
            ),
          ),
        ),
      ],
    );
  }
}
