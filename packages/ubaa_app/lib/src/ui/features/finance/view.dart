import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/chip_strip.dart';
import '../../common/detail_fields.dart';
import '../../common/search_field.dart';
import '../../common/state_panel.dart';
import '../../common/tag.dart';
import '../../shared/app_bar_slot.dart'
    show UiUtilitySyncScope, UiUtilitySyncState;
import '../../shared/dialogs/sheet.dart';
import '../../shared/loading.dart';
import '../../shared/refresh.dart';
import '../../shared/sync_status.dart' show uiIsTouchPlatform, uiOldestUpdate;
import '../../shared/text.dart' show uiFormatYuanCents, uiNonBlank;
import '../../shared/when.dart' show uiClock, uiDay, uiCampusNow;
import '../../theme.dart';
part 'list.dart';

/// 金额以整数分保存，显示时补千分位与两位小数；缺失显示破折号，零值照常显示。
String financeYuan(int? cents) =>
    cents == null ? '—' : uiFormatYuanCents(cents);

const _noBankNote = '记录来自财务系统的收入查询信息，实际到账以银行为准。';
const _privateBalanceNote = '记录来自财务系统的报销查询信息，实际到账以银行为准。';
const _footerNote = '记录来自学校财务查询系统的收入查询与报销查询信息\n报销款不计入学生收入，实际到账以银行为准';

enum _FinanceCategory {
  all('全部类别'),
  income('学生收入'),
  reimbursement('报销');

  const _FinanceCategory(this.label);
  final String label;
}

/// 财务查询页面：学生收入与报销款在同一时间流展示，但保持独立读取和金额语义。
class FinanceView extends StatefulWidget {
  const FinanceView({
    required this.service,
    this.scopeKey,
    this.connecting = false,
    super.key,
  });
  final FinanceService? service;
  final Object? scopeKey;
  final bool connecting;
  @override
  State<FinanceView> createState() => _FinanceViewState();
}

class _FinanceViewState extends State<FinanceView> {
  static const _syncKey = 'finance';
  static const _all = '';
  final _search = TextEditingController();
  ReadResult<FinanceIncomes>? _snapshot;
  ReadResult<FinancePrivateReimbursements>? _privateSnapshot;
  bool _incomeLoading = false;
  bool _privateLoading = false;
  bool _pulling = false;
  UiError? _error;
  UiError? _privateError;
  String _keyword = '';
  _FinanceCategory _category = _FinanceCategory.all;
  bool get _loading => _incomeLoading || _privateLoading;

  /// 多个年份时默认选最近一年，[_all] 表示全部年份。
  String? _year;
  int _revision = 0;
  Future<void>? _pending;

  @override
  void initState() {
    super.initState();
    unawaited(_load(withCache: true));
  }

  @override
  void didUpdateWidget(covariant FinanceView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service) ||
        oldWidget.scopeKey != widget.scopeKey ||
        (oldWidget.connecting && !widget.connecting)) {
      final sameAccount =
          widget.scopeKey != null && oldWidget.scopeKey == widget.scopeKey;
      _revision++;
      _pending = null;
      if (!sameAccount) {
        _snapshot = null;
        _privateSnapshot = null;
        _year = null;
        _category = _FinanceCategory.all;
      }
      _error = null;
      _privateError = null;
      _incomeLoading = false;
      _privateLoading = false;
      unawaited(
        _load(
          withCache:
              !sameAccount || _snapshot == null || _privateSnapshot == null,
        ),
      );
    }
  }

  @override
  void deactivate() {
    UiUtilitySyncScope.publish(context, _syncKey, null);
    super.deactivate();
  }

  @override
  void dispose() {
    _revision++;
    _search.dispose();
    super.dispose();
  }

  /// 下拉、按钮与重试加入同一次进行中的读取。
  Future<void> _load({bool withCache = false, bool pulling = false}) {
    if (_pending case final pending?) return pending;
    _pulling = pulling;
    late final Future<void> read;
    read = _fetch(withCache).whenComplete(() {
      if (identical(_pending, read)) _pending = null;
    });
    return _pending = read;
  }

  Future<void> _fetch(bool withCache) async {
    final service = widget.service;
    if (service == null || (widget.connecting && !withCache)) return;
    final revision = ++_revision;
    bool current() => mounted && revision == _revision;

    UiError readError(Object error) => error is UiError
        ? error
        : const UiError(
            code: UbaaErrorCode.internalError,
            title: '财务记录读取失败',
            message: '读取失败，请稍后重试',
          );

    if (current()) {
      setState(() {
        _incomeLoading = true;
        _privateLoading = true;
        _error = null;
        _privateError = null;
      });
    }

    Future<void> loadIncome() async {
      if (withCache && _snapshot == null) {
        try {
          final cached = await service.cached();
          if (!current()) return;
          if (cached != null && _snapshot == null) {
            setState(() => _snapshot = cached);
          }
        } on Object {
          if (!current()) return;
        }
      }
      if (widget.connecting) {
        if (current()) setState(() => _incomeLoading = false);
        return;
      }
      try {
        final fresh = await service.refresh();
        if (!current()) return;
        setState(() => _snapshot = fresh);
      } on Object catch (error) {
        if (!current()) return;
        setState(() => _error = readError(error));
      } finally {
        if (current()) setState(() => _incomeLoading = false);
      }
    }

    Future<void> loadPrivate() async {
      if (withCache && _privateSnapshot == null) {
        try {
          final cached = await service.cachedPrivateReimbursements();
          if (!current()) return;
          if (cached != null && _privateSnapshot == null) {
            setState(() => _privateSnapshot = cached);
          }
        } on Object {
          if (!current()) return;
        }
      }
      if (widget.connecting) {
        if (current()) setState(() => _privateLoading = false);
        return;
      }
      try {
        final fresh = await service.refreshPrivateReimbursements();
        if (!current()) return;
        setState(() => _privateSnapshot = fresh);
      } on Object catch (error) {
        if (!current()) return;
        setState(() => _privateError = readError(error));
      } finally {
        if (current()) setState(() => _privateLoading = false);
      }
    }

    await Future.wait([loadIncome(), loadPrivate()]);
  }

  ({String message, UiError error})? _inlineError() {
    final incomeError = _error;
    final privateError = _privateError;
    if (incomeError != null && privateError != null) {
      return (
        message: '刷新失败：${incomeError.message}。以下为上次的记录',
        error: incomeError,
      );
    }
    if (incomeError != null) {
      final suffix = _snapshot != null ? '以下学生收入为上次的记录' : '当前仅展示报销款记录';
      return (
        message: '学生收入刷新失败：${incomeError.message}。$suffix',
        error: incomeError,
      );
    }
    if (privateError != null) {
      final suffix = _privateSnapshot != null ? '报销款为上次的记录' : '当前仅展示学生收入记录';
      return (
        message: '报销款刷新失败：${privateError.message}。$suffix',
        error: privateError,
      );
    }
    return null;
  }

  List<Widget> _buildHeaderChildren({
    required bool desktop,
    required bool showCategoryFilter,
    required List<String> years,
    required String year,
    required String keyword,
    required bool hasAnyRecords,
    required bool hasCategoryRecords,
    required List<_FinanceStreamEntry> visible,
  }) {
    final scopePrefix = keyword.isNotEmpty
        ? '搜索结果'
        : year == _all
        ? '全部'
        : '$year年';
    return [
      Row(
        children: [
          Expanded(
            child: UiSearchField(
              controller: _search,
              hintText: '搜索项目、摘要、部门或凭证号',
              onChanged: (value) => setState(() => _keyword = value),
            ),
          ),
          if (desktop) ...[
            const SizedBox(width: 8),
            IconButton(
              tooltip: '刷新',
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ],
      ),
      if (showCategoryFilter) ...[
        const SizedBox(height: 12),
        UiChipStrip(
          spacing: 8,
          bleed: true,
          children: [
            for (final option in _FinanceCategory.values)
              ChoiceChip(
                label: Text(option.label),
                selected: _category == option,
                onSelected: (_) => setState(() => _category = option),
              ),
          ],
        ),
      ],
      if (years.length > 1) ...[
        const SizedBox(height: 12),
        UiChipStrip(
          spacing: 8,
          bleed: true,
          children: [
            for (final option in [...years, _all])
              ChoiceChip(
                label: Text(option == _all ? '全部' : '$option年'),
                selected: year == option,
                onSelected: (_) => setState(() => _year = option),
              ),
          ],
        ),
      ],
      if (_inlineError() case final inline?) ...[
        const SizedBox(height: 8),
        UiInlineRetry(
          message: inline.message,
          error: inline.error,
          onRetry: _loading ? null : _load,
        ),
      ],
      if (visible.isNotEmpty) ...[
        const SizedBox(height: 12),
        _FinanceSummary(scopePrefix: scopePrefix, entries: visible),
      ],
      const SizedBox(height: 16),
      if (!hasAnyRecords)
        UiStatePanel(
          compact: true,
          icon: Icons.receipt_long_outlined,
          title: '暂无收入记录',
          detail: _privateError != null
              ? '财务系统当前没有返回本人的学生收入记录'
              : '财务系统当前没有返回本人的收入或报销款记录',
        )
      else if (!hasCategoryRecords)
        UiStatePanel(
          compact: true,
          icon: Icons.receipt_long_outlined,
          title: _category == _FinanceCategory.reimbursement
              ? '暂无报销款记录'
              : '暂无学生收入记录',
        )
      else if (visible.isEmpty)
        const UiStatePanel(
          compact: true,
          icon: Icons.search_off_outlined,
          title: '没有匹配的记录',
        ),
    ];
  }

  Widget? _buildUnavailable(bool hasRecords) {
    if (widget.service == null) {
      return const UiStatePanel(
        icon: Icons.block_outlined,
        title: '此版本暂不支持财务查询',
      );
    }
    final waitingForMissingStream =
        (_incomeLoading && _snapshot == null) ||
        (_privateLoading && _privateSnapshot == null);
    if (!hasRecords && waitingForMissingStream) {
      return PullToRefresh(
        onRefresh: () => _load(pulling: true),
        child: const RefreshViewport(child: LoadingPlaceholder()),
      );
    }
    final primaryFailedWithoutRecords =
        !hasRecords && _snapshot == null && _error != null;
    if ((_snapshot == null && _privateSnapshot == null) ||
        primaryFailedWithoutRecords) {
      final error = _error ?? _privateError;
      return PullToRefresh(
        onRefresh: () => _load(pulling: true),
        child: RefreshViewport(
          child: error != null
              ? UiStatePanel(
                  icon: Icons.cloud_off_outlined,
                  title: '财务记录读取失败',
                  detail: error.message,
                  error: error,
                  action: '重试',
                  actionIcon: Icons.refresh,
                  onAction: _load,
                )
              : const LoadingPlaceholder(),
        ),
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final hasScope = UiUtilitySyncScope.hasScope(context);
    if (hasScope) {
      UiUtilitySyncScope.publish(
        context,
        _syncKey,
        widget.service == null
            ? null
            : UiUtilitySyncState(
                onRefresh: _load,
                busy: (_loading && !_pulling) || widget.connecting,
                updatedAt: uiOldestUpdate([
                  _snapshot?.evidence?.fetchedAt,
                  _privateSnapshot?.evidence?.fetchedAt,
                ]),
              ),
      );
    }
    final incomeEntries = _snapshot?.data.entries ?? const <FinanceIncome>[];
    final privateEntries =
        _privateSnapshot?.data.entries ?? const <FinancePrivateReimbursement>[];
    final allEntries = <_FinanceStreamEntry>[
      for (final entry in incomeEntries) _FinanceStreamEntry.income(entry),
      for (final entry in privateEntries)
        _FinanceStreamEntry.reimbursement(entry),
    ];
    if (_buildUnavailable(allEntries.isNotEmpty) case final unavailable?) {
      return unavailable;
    }
    final showCategoryFilter =
        (incomeEntries.isNotEmpty && privateEntries.isNotEmpty) ||
        _category != _FinanceCategory.all;
    final categoryEntries = switch (_category) {
      _FinanceCategory.all => allEntries,
      _FinanceCategory.income => [
        for (final entry in allEntries)
          if (entry.income != null) entry,
      ],
      _FinanceCategory.reimbursement => [
        for (final entry in allEntries)
          if (entry.reimbursement != null) entry,
      ],
    };
    final periods = _FinancePeriods.of(categoryEntries);
    final years = periods.years;
    final year = switch (_year) {
      _ when years.length <= 1 => _all,
      final String picked when picked == _all || years.contains(picked) =>
        picked,
      _ => years.first,
    };
    final keyword = _keyword.trim().toLowerCase();
    final groups = periods.groups
        .where((g) => year == _all || g.year == year)
        .map((g) => g.where(keyword))
        .where((g) => g.entries.isNotEmpty)
        .toList();
    final visible = [for (final g in groups) ...g.entries];
    final showInlineRefresh = !uiIsTouchPlatform(context) && !hasScope;
    final insets = UbaaTheme.pageInsets(context, top: 8);
    return PullToRefresh(
      onRefresh: () => _load(pulling: true),
      child: CustomScrollView(
        key: const PageStorageKey<String>('finance-page'),
        slivers: [
          if (_loading && !_pulling && !hasScope)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: insets.left),
                child: const LoadingPlaceholder(compact: true),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              insets.left,
              insets.top,
              insets.right,
              0,
            ),
            sliver: SliverList.list(
              children: _buildHeaderChildren(
                desktop: showInlineRefresh,
                showCategoryFilter: showCategoryFilter,
                years: years,
                year: year,
                keyword: keyword,
                hasAnyRecords: allEntries.isNotEmpty,
                hasCategoryRecords: categoryEntries.isNotEmpty,
                visible: visible,
              ),
            ),
          ),
          if (visible.isNotEmpty)
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: insets.left),
              sliver: SliverList.builder(
                itemCount: groups.length,
                itemBuilder: (context, index) {
                  final group = groups[index];
                  return _FinanceMonth(
                    key: ValueKey('finance-${group.year}-${group.month}'),
                    group: group,
                    showYear: year == _all,
                    onOpen: (entry) => _openDetail(context, entry),
                  );
                },
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              insets.left,
              8,
              insets.right,
              insets.bottom,
            ),
            sliver: SliverToBoxAdapter(
              child: _FinanceFooter(
                income: _snapshot,
                privateReimbursements: _privateSnapshot,
                count: allEntries.length,
                refreshing: _loading,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _openDetail(BuildContext context, _FinanceStreamEntry item) {
    if (item.income case final entry?) {
      _openIncomeDetail(context, entry);
    } else if (item.reimbursement case final entry?) {
      _openPrivateReimbursementDetail(context, entry);
    }
  }

  void _openIncomeDetail(BuildContext context, FinanceIncome entry) {
    final period = _FinancePeriods.periodOf(entry);
    final date = _parseDate(entry.recordedDate);
    unawaited(
      showUiSheet<void>(
        context,
        builder: (context) => UiSheetBody(
          title: _title(entry),
          subtitle: _subtitle(entry),
          children: [
            _FinanceHeadline(label: '实发', cents: entry.paidCents),
            const SizedBox(height: 12),
            DetailField(label: '应发金额', value: financeYuan(entry.amountCents)),
            DetailField(label: '扣税', value: financeYuan(entry.taxCents)),
            DetailField(label: '实发金额', value: financeYuan(entry.paidCents)),
            DetailField(
              label: '部门名称',
              value: uiNonBlank(entry.department) ?? '—',
            ),
            DetailField(
              label: '项目编号',
              value: uiNonBlank(entry.projectCode) ?? '—',
            ),
            DetailField(
              label: '项目名称',
              value: uiNonBlank(entry.projectName) ?? '—',
            ),
            DetailField(label: '税率', value: uiNonBlank(entry.taxRate) ?? '—'),
            if (period != null)
              DetailField(label: '所属年月', value: '${period.$1}年${period.$2}月'),
            DetailField(
              label: '录入日期',
              value: date == null
                  ? uiNonBlank(entry.recordedDate) ?? '—'
                  : '${date.year}年${date.month}月${date.day}日',
            ),
            DetailField(label: '流水号', value: entry.id),
            const SizedBox(height: 12),
            const UiInfoRow(icon: Icons.info_outline, text: _noBankNote),
          ],
        ),
      ),
    );
  }

  void _openPrivateReimbursementDetail(
    BuildContext context,
    FinancePrivateReimbursement entry,
  ) {
    final date = _parseDate(entry.voucherDate);
    final voucher = uiNonBlank(entry.voucherNumber);
    unawaited(
      showUiSheet<void>(
        context,
        builder: (context) => UiSheetBody(
          title: _privateTitle(entry),
          children: [
            _FinanceHeadline(label: '报销金额', cents: entry.balanceCents),
            const SizedBox(height: 12),
            DetailField(label: '交易状态', value: _statusLabel(entry)),
            DetailField(label: '摘要', value: uiNonBlank(entry.summary) ?? '—'),
            DetailField(
              label: '凭证日期',
              value: date == null
                  ? uiNonBlank(entry.voucherDate) ?? '—'
                  : '${date.year}年${date.month}月${date.day}日',
            ),
            DetailField(label: '凭证编号', value: voucher ?? '—'),
            DetailField(label: '分录编号', value: entry.entryNumber),
            DetailField(
              label: '对方单位',
              value: uiNonBlank(entry.counterparty) ?? '—',
            ),
            DetailField(
              label: '对方银行',
              value: uiNonBlank(entry.counterpartyBank) ?? '—',
            ),
            const SizedBox(height: 12),
            const UiInfoRow(
              icon: Icons.info_outline,
              text: _privateBalanceNote,
            ),
          ],
        ),
      ),
    );
  }
}

String _title(FinanceIncome e) =>
    uiNonBlank(e.project) ?? uiNonBlank(e.description) ?? '收入记录';

/// 项目名之外的摘要；没有项目名时摘要已作为标题，不再重复。
String? _subtitle(FinanceIncome e) =>
    uiNonBlank(e.project) == null ? null : uiNonBlank(e.description);

/// 列表行的次要信息：录入日期在前保证可见，项目名称和部门用于区分同名发放项目，
/// 超长时整行截断；与标题重复的项目名称不再显示。
String? _rowMeta(FinanceIncome e, DateTime? date) {
  final projectName = uiNonBlank(e.projectName);
  final parts = [
    if (date != null) '${uiDay(date, now: uiCampusNow())}录入',
    if (projectName != null && projectName != _title(e)) projectName,
    ?uiNonBlank(e.department),
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

final _datePattern = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})');
DateTime? _parseDate(String? raw) {
  final m = _datePattern.firstMatch(raw?.trim() ?? '');
  if (m == null) return null;
  return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
}

class _FinanceFooter extends StatelessWidget {
  const _FinanceFooter({
    required this.income,
    required this.privateReimbursements,
    required this.count,
    required this.refreshing,
  });
  final ReadResult<FinanceIncomes>? income;
  final ReadResult<FinancePrivateReimbursements>? privateReimbursements;
  final int count;
  final bool refreshing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final snapshots = <DataEvidence>[
      ?income?.evidence,
      ?privateReimbursements?.evidence,
    ];
    if (snapshots.isEmpty) return Text('共 $count 条', style: style);
    final capacity = snapshots.any(
      (s) => s.cacheFailure == CacheError.capacity,
    );
    final cachedSnapshots = snapshots
        .where((snapshot) => snapshot.origin == DataOrigin.persisted)
        .toList();
    final cached = cachedSnapshots.isNotEmpty;
    final reference = (cached ? cachedSnapshots : snapshots)
        .map((snapshot) => snapshot.fetchedAt)
        .reduce(
          (a, b) => cached ? (a.isBefore(b) ? a : b) : (a.isAfter(b) ? a : b),
        );
    final at = homeCampusTime(reference);
    final time = '${uiDay(at, now: uiCampusNow())} ${uiClock(at)}';
    final suffix = cached
        ? refreshing
              ? '（正在更新）'
              : cachedSnapshots.length == snapshots.length
              ? '（离线记录）'
              : '（含离线记录）'
        : '';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('共 $count 条，更新于 $time$suffix', style: style),
          if (capacity) ...[
            const SizedBox(height: 4),
            Text(
              '手机存储空间不足，本次内容未能保存。',
              style: style?.copyWith(color: theme.colorScheme.error),
            ),
          ],
          const SizedBox(height: 4),
          Text(_footerNote, style: style),
        ],
      ),
    );
  }
}
