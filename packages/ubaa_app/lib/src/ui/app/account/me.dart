import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/theme.dart';
import '../../common/section.dart';
import '../../common/error_card.dart' show uiErrorDetailsAction;
import '../../shared/text.dart' show uiNonBlank;
import '../../shared/when.dart' show uiClock;
import '../../shared/layout/rail_identity.dart' show UiUserAvatar;

/// “我的”：身份、校园账户与校园网流量。
///
/// 数据未接入时各项显示占位；单项失败只影响对应位置。
class MeView extends StatelessWidget {
  const MeView({
    super.key,
    required this.user,
    this.overview,
    this.showShortcuts = true,
    this.hasUpdateBadge = false,
    this.settingsSubtitle,
    this.onOpenSettings,
    this.onOpenAbout,
    this.onLogout,
    this.onOpenBhpan,
    this.onOpenLibraryLoans,
    this.onOpenMail,
  });

  final UserSummary? user;
  final CampusAccountOverview? overview;

  /// 窄屏没有侧边栏，在页尾提供设置、关于和退出。
  final bool showShortcuts;
  final bool hasUpdateBadge;
  final String? settingsSubtitle;
  final VoidCallback? onOpenSettings, onOpenAbout, onLogout;
  final VoidCallback? onOpenBhpan, onOpenLibraryLoans, onOpenMail;

  @override
  Widget build(BuildContext context) {
    final overview = this.overview ?? const CampusAccountOverview();
    final profileNotice = uiNonBlank(user?.profileNotice);
    return ListView(
      key: const PageStorageKey<String>('me-page'),
      padding: UbaaTheme.pageInsets(context, top: 8),
      children: [
        _IdentityHeader(
          key: const ValueKey('me-profile'),
          user: user,
          identity: overview.identity,
        ),
        if (profileNotice != null) ...[
          const SizedBox(height: 8),
          _InlineNotice(profileNotice, stale: true),
        ],
        if (overview.identity.issue case final issue?)
          ListTile(
            title: Text(issue.message),
            onTap: uiErrorDetailsAction(context, issue),
            trailing: const Icon(Icons.info_outline),
          ),
        const SizedBox(height: 16),
        const UiSectionTitle('校园账户'),
        _MetricsPanel(
          section: overview.metrics,
          onOpenBhpan: onOpenBhpan,
          onOpenLibraryLoans: onOpenLibraryLoans,
          onOpenMail: onOpenMail,
        ),
        if (uiErrorDetailsAction(context, overview.metrics.issue)
            case final details?)
          TextButton(onPressed: details, child: const Text('错误详情')),
        const SizedBox(height: 24),
        const UiSectionTitle('校园网流量'),
        _NetworkPanel(section: overview.network),
        if (uiErrorDetailsAction(context, overview.network.issue)
            case final details?)
          TextButton(onPressed: details, child: const Text('错误详情')),
        if (showShortcuts) ...[
          const SizedBox(height: 24),
          _Shortcuts(
            hasUpdateBadge: hasUpdateBadge,
            settingsSubtitle: settingsSubtitle,
            onOpenSettings: onOpenSettings,
            onOpenAbout: onOpenAbout,
            onLogout: onLogout,
          ),
        ],
        const SizedBox(height: 8),
      ],
    );
  }
}

class _IdentityHeader extends StatelessWidget {
  const _IdentityHeader({
    super.key,
    required this.user,
    required this.identity,
  });
  final UserSummary? user;
  final CampusSection<PortalProfile> identity;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final user = this.user;
    final name = uiNonBlank(user?.preferredName) ?? '未登录';
    final studentId = uiNonBlank(user?.schoolId) ?? uiNonBlank(user?.username);
    final username = uiNonBlank(user?.username);
    final portal = identity.data;
    final identityLabel = uiNonBlank(portal?.identity);
    final department =
        uiNonBlank(portal?.department) ?? uiNonBlank(user?.department);
    final subtitleParts = <String>[
      if (studentId != null && studentId != name) studentId,
      if (username != null && username != studentId && username != name)
        username,
      if (department != null) department,
    ];
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            UiUserAvatar(user: user, size: 44),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (identityLabel != null) ...[
                        const SizedBox(width: 8),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: scheme.secondaryContainer,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            child: Text(
                              identityLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSecondaryContainer,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (subtitleParts.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitleParts.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 单个指标在界面上的状态。
sealed class _TileValue {
  const _TileValue();
}

class _TileText extends _TileValue {
  const _TileText(
    this.value, {
    this.unit,
    this.prefix,
    this.emphasis = false,
    this.low = false,
  });
  final String value;
  final String? unit, prefix;
  final bool emphasis;

  /// 余额偏低，用提醒色显示。
  final bool low;
}

class _TileFailed extends _TileValue {
  const _TileFailed([this.message = '读取失败', this.issue]);
  final UiError? issue;
  final String message;
}

class _TilePending extends _TileValue {
  const _TilePending({required this.loading});
  final bool loading;
}

/// 容量单位统一写成 GB、MB、KB；上游只给单个字母时补全，其余原样显示。
String? _unit(String raw) => switch (uiNonBlank(raw)) {
  final unit? when const {'G', 'M', 'K', 'T'}.contains(unit.toUpperCase()) =>
    '${unit.toUpperCase()}B',
  final other => other,
};

/// 上游可能返回未舍入的浮点值（如 10.659999999999998），只在显示时保留两位。
/// [fixed] 为金额补足两位；其余数量舍入后省略末尾零。
String _decimal(String raw, {bool fixed = false}) {
  // 纯十进制字符串舍入到两位小数，避免 double 丢失大金额的整数位，且不依赖 BigInt。
  final match = RegExp(
    r'^([+-]?)(\d+)(?:\.(\d*))?(?:[eE]([+-]?\d+))?$',
  ).firstMatch(raw);
  if (match == null) return raw;
  final fraction = match[3] ?? '';
  final exponent = int.tryParse(match[4] ?? '0');
  if (exponent == null || exponent.abs() > 100) return raw;
  var rawDigits = '${match[2]}$fraction';
  final shift = fraction.length - exponent - 2;
  if (shift > 0) {
    if (shift >= rawDigits.length) {
      final roundUp =
          shift == rawDigits.length &&
          rawDigits.isNotEmpty &&
          rawDigits.codeUnitAt(0) >= 0x35; // '5'
      rawDigits = roundUp ? '1' : '0';
    } else {
      final cut = rawDigits.length - shift;
      final roundUp = rawDigits.codeUnitAt(cut) >= 0x35; // '5'
      final kept = rawDigits.substring(0, cut).codeUnits.toList();
      if (roundUp) {
        var carry = 1;
        for (var i = kept.length - 1; i >= 0 && carry > 0; i--) {
          final next = kept[i] - 0x30 + carry;
          kept[i] = 0x30 + (next % 10);
          carry = next ~/ 10;
        }
        if (carry > 0) kept.insert(0, 0x31);
      }
      rawDigits = String.fromCharCodes(kept);
    }
  } else if (shift < 0) {
    rawDigits = '$rawDigits${'0' * (-shift)}';
  }
  rawDigits = rawDigits.replaceFirst(RegExp(r'^0+(?=\d)'), '');
  final digits = rawDigits.padLeft(3, '0');
  final isZero = RegExp(r'^0+$').hasMatch(digits);
  final sign = match[1] == '-' && !isZero ? '-' : '';
  final text =
      '$sign${digits.substring(0, digits.length - 2)}.${digits.substring(digits.length - 2)}';
  return fixed ? text : text.replaceFirst(RegExp(r'\.?0+$'), '');
}

class _MetricsPanel extends StatelessWidget {
  const _MetricsPanel({
    required this.section,
    this.onOpenBhpan,
    this.onOpenLibraryLoans,
    this.onOpenMail,
  });
  final CampusSection<CampusMetrics> section;
  final VoidCallback? onOpenBhpan, onOpenLibraryLoans, onOpenMail;

  _TileValue _amount(CampusMetric<CampusAmount>? metric, {bool money = false}) {
    return switch (metric) {
      CampusMetricValue(:final value) =>
        money && (value.unit.isEmpty || value.unit == '元')
            ? _TileText(
                _decimal(value.value, fixed: true),
                prefix: '¥',
                // 不足十元时提醒充值。
                low: (double.tryParse(value.value) ?? double.infinity) < 10,
              )
            : _TileText(_decimal(value.value), unit: _unit(value.unit)),
      CampusMetricFailure(:final message, :final error) => _TileFailed(
        message,
        error,
      ),
      null =>
        section.error != null
            ? const _TileFailed()
            : _TilePending(loading: section.loading),
    };
  }

  _TileValue _count(CampusMetric<int>? metric, String unit) {
    return switch (metric) {
      CampusMetricValue(:final value) => _TileText(
        '$value',
        unit: unit,
        emphasis: value > 0,
      ),
      CampusMetricFailure(:final message, :final error) => _TileFailed(
        message,
        error,
      ),
      null =>
        section.error != null
            ? const _TileFailed()
            : _TilePending(loading: section.loading),
    };
  }

  @override
  Widget build(BuildContext context) {
    final metrics = section.data;
    final balances = [
      _MetricTile(
        key: const ValueKey('me-metric-card'),
        icon: Icons.credit_card_outlined,
        label: '校园卡',
        value: _amount(metrics?.cardBalance, money: true),
        large: true,
      ),
      _MetricTile(
        key: const ValueKey('me-metric-network-fee'),
        icon: Icons.wifi_outlined,
        label: '网费',
        value: _amount(metrics?.networkBalance, money: true),
        large: true,
      ),
    ];
    final counts = [
      _MetricTile(
        key: const ValueKey('me-metric-mail'),
        icon: Icons.mail_outline,
        label: '未读邮件',
        value: _count(metrics?.unreadMail, '封'),
        onTap: onOpenMail,
      ),
      _MetricTile(
        key: const ValueKey('me-metric-books'),
        icon: Icons.menu_book_outlined,
        label: '待还图书',
        value: _count(metrics?.borrowedBooks, '本'),
        onTap: onOpenLibraryLoans,
      ),
      _MetricTile(
        key: const ValueKey('me-metric-cloud'),
        icon: Icons.cloud_outlined,
        // 窄卡片还要放箭头，两字标签不被截断。
        label: '云盘',
        value: _amount(metrics?.cloudStorageRemaining),
        onTap: onOpenBhpan,
      ),
    ];
    Widget row(List<Widget> tiles, {double? minHeight}) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, tile) in tiles.indexed) ...[
          if (i > 0) const SizedBox(width: 12),
          Expanded(
            child: minHeight == null
                ? tile
                : ConstrainedBox(
                    constraints: BoxConstraints(minHeight: minHeight),
                    child: tile,
                  ),
          ),
        ],
      ],
    );
    final staleNotice = _staleMetricsNotice(metrics);
    final notice = staleNotice ?? section.error;
    final theme = Theme.of(context);
    final wideTileHeight =
        MediaQuery.textScalerOf(context).scale(
          (theme.textTheme.headlineSmall?.fontSize ?? 24) * 1.3 +
              (theme.textTheme.bodyMedium?.fontSize ?? 14) * 1.3,
        ) +
        40;
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (constraints.maxWidth >= 760)
            row([...balances, ...counts], minHeight: wideTileHeight)
          else if (MediaQuery.textScalerOf(context).scale(10) > 13) ...[
            // 大字号下三列放不下标签，改为两列。
            row(balances),
            const SizedBox(height: 12),
            row(counts.sublist(0, 2)),
            const SizedBox(height: 12),
            row([counts[2], const SizedBox.shrink()]),
          ] else ...[
            row(balances),
            const SizedBox(height: 12),
            row(counts),
          ],
          if (notice != null) ...[
            const SizedBox(height: 8),
            _InlineNotice(notice, stale: staleNotice != null),
          ],
        ],
      ),
    );
  }

  /// 有值的指标及其取得时间。
  static List<(String, DateTime)> _values(CampusMetrics? metrics) {
    if (metrics == null) return const [];
    return [
      for (final (label, metric) in <(String, CampusMetric<Object>?)>[
        ('校园卡', metrics.cardBalance),
        ('网费', metrics.networkBalance),
        ('未读邮件', metrics.unreadMail),
        ('待还图书', metrics.borrowedBooks),
        ('云盘', metrics.cloudStorageRemaining),
      ])
        if (metric case CampusMetricValue(:final fetchedAt)) (label, fetchedAt),
    ];
  }

  /// 本次未能更新而显示上次结果时，说明是哪一次的数据，并提示联网后更新。
  String? _staleMetricsNotice(CampusMetrics? metrics) {
    final values = _values(metrics);
    if (values.isEmpty || section.loading) return null;
    final newest = values
        .map((v) => v.$2)
        .reduce((a, b) => a.isAfter(b) ? a : b);
    if (section.error != null) {
      if (!section.isNetworkFailure) return null;
      return '显示的是 ${_stamp(newest)} 更新的数据，联网后会自动更新';
    }
    // 整组刷新成功但个别项沿用旧值（如杭州网费只能在校园网内读取）。
    final old = [
      for (final (label, at) in values)
        if (newest.difference(at) > const Duration(minutes: 2)) (label, at),
    ];
    if (old.isEmpty) return null;
    final oldest = old.map((v) => v.$2).reduce((a, b) => a.isBefore(b) ? a : b);
    return '${old.map((v) => v.$1).join('、')}为 ${_stamp(oldest)} 的数据，联网后会自动更新';
  }
}

/// 上次更新时间，按本机时区显示为“11月26日 16:10”。
String _stamp(DateTime at) {
  final local = at.toLocal();
  return '${local.month}月${local.day}日 ${uiClock(local)}';
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    this.large = false,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final _TileValue value;
  final bool large;

  /// 可点开的指标（如云盘）在标签行末尾显示箭头。
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final valueStyle =
        (large ? theme.textTheme.headlineSmall : theme.textTheme.titleLarge)
            ?.copyWith(fontWeight: FontWeight.w500);
    final unitStyle = theme.textTheme.bodyMedium?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final valueLineHeight = MediaQuery.textScalerOf(
      context,
    ).scale((valueStyle?.fontSize ?? 22) * 1.3);
    final Widget display = switch (value) {
      _TileText(
        :final value,
        :final unit,
        :final prefix,
        :final emphasis,
        :final low,
      ) =>
        Text.rich(
          TextSpan(
            children: [
              if (prefix != null) TextSpan(text: '$prefix ', style: unitStyle),
              TextSpan(
                text: value,
                style: valueStyle?.copyWith(
                  color: low
                      ? UbaaTheme.warning(scheme)
                      : emphasis
                      ? scheme.primary
                      : null,
                ),
              ),
              if (unit != null) TextSpan(text: ' $unit', style: unitStyle),
            ],
          ),
          maxLines: 1,
        ),
      _TileFailed(:final issue) when issue?.issueId != null => TextButton(
        onPressed: uiErrorDetailsAction(context, issue),
        child: const Text('错误详情'),
      ),
      _TileFailed(:final message) => Text(
        message,
        style: theme.textTheme.bodyMedium?.copyWith(color: scheme.error),
      ),
      // 读取进度由页面顶部线性进度条统一呈现，卡片内保持中性占位。
      _TilePending() => Text(
        '—',
        style: valueStyle?.copyWith(color: scheme.outline),
      ),
    };
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _header(theme, scheme),
              SizedBox(height: large ? 12 : 10),
              // 数值行固定高度：数值、读取中、失败之间切换时卡片不跳动，
              // 并避免缩放文本在等高行内报告不一致的固有高度。
              SizedBox(
                height: valueLineHeight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.bottomStart,
                  child: display,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(ThemeData theme, ColorScheme scheme) => Row(
    children: [
      Icon(icon, size: 18, color: scheme.primary),
      const SizedBox(width: 4),
      Expanded(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
      if (onTap != null) ...[
        const SizedBox(width: 4),
        Icon(Icons.chevron_right, size: 16, color: scheme.onSurfaceVariant),
      ],
    ],
  );
}

class _NetworkPanel extends StatelessWidget {
  const _NetworkPanel({required this.section});
  final CampusSection<NetworkUsage> section;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final usage = section.data;
    final children = <Widget>[];
    if (usage != null && usage.products.isNotEmpty) {
      for (final (i, product) in usage.products.indexed) {
        if (i > 0) children.add(const SizedBox(height: 12));
        children.add(
          _NetworkProductCard(
            product: product,
            includesPackages: !usage.remainingExcludesPackages,
          ),
        );
      }
    } else {
      children.add(
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                Icon(
                  Icons.network_check_outlined,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    section.loading
                        ? '正在获取校园网流量…'
                        : usage != null
                        ? '当前账号没有网络产品'
                        : '暂无流量数据',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (section.error case final error?) {
      children.add(const SizedBox(height: 8));
      // 有上次结果时照常显示，只说明数据时间并提示联网更新。
      children.add(
        usage != null && section.isNetworkFailure
            ? _InlineNotice(
                '流量为 ${_stamp(usage.fetchedAtTime)} 的数据，联网后会自动更新',
                stale: true,
              )
            : _InlineNotice(error),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

class _NetworkProductCard extends StatelessWidget {
  const _NetworkProductCard({
    required this.product,
    required this.includesPackages,
  });
  final NetworkProductUsage product;
  final bool includesPackages;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Widget figure(String label, CampusAmount amount, {bool primary = false}) =>
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: _decimal(amount.value),
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w500,
                          color: primary ? scheme.primary : null,
                        ),
                      ),
                      if (_unit(amount.unit) case final unit?)
                        TextSpan(
                          text: ' $unit',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                  maxLines: 1,
                ),
              ),
            ],
          ),
        );
    final freeRemaining = product.freeRemaining;
    final billableRemaining = product.billableRemaining;
    final freeProgress = _freeProgress(product);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.router_outlined, size: 18, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    product.productName,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 没有的剩余项不显示，也不补零。
                figure('已用', product.used),
                if (freeRemaining != null) ...[
                  const SizedBox(width: 12),
                  figure('免费剩余', freeRemaining, primary: true),
                ],
                if (billableRemaining != null) ...[
                  const SizedBox(width: 12),
                  figure('计费剩余', billableRemaining),
                ],
              ],
            ),
            if (includesPackages && freeRemaining != null) ...[
              const SizedBox(height: 8),
              Text(
                '免费剩余含套餐可用流量',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            // 免费额度的使用进度：已用 ÷（已用 + 免费剩余）。
            if (freeProgress case final progress?) ...[
              const SizedBox(height: 14),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 6,
                  backgroundColor: scheme.surfaceContainerHighest,
                  color: progress >= .9
                      ? UbaaTheme.warning(scheme)
                      : scheme.primary,
                  semanticsLabel: '免费流量已用',
                  semanticsValue: '${(progress * 100).round()}',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 免费额度的使用进度：已用 ÷（已用 + 免费剩余）；单位不同或数值无效时不显示。
double? _freeProgress(NetworkProductUsage product) {
  final freeRemaining = product.freeRemaining;
  final used = double.tryParse(product.used.value);
  final free = freeRemaining == null
      ? null
      : double.tryParse(freeRemaining.value);
  return used != null &&
          free != null &&
          used >= 0 &&
          free >= 0 &&
          used + free > 0 &&
          product.used.unit == freeRemaining?.unit
      ? used / (used + free)
      : null;
}

class _InlineNotice extends StatelessWidget {
  const _InlineNotice(this.message, {this.stale = false});
  final String message;

  /// 显示旧数据的说明用中性色，不按错误显示。
  final bool stale;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = stale
        ? theme.colorScheme.onSurfaceVariant
        : theme.colorScheme.error;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            stale ? Icons.history : Icons.error_outline,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

class _Shortcuts extends StatelessWidget {
  const _Shortcuts({
    this.hasUpdateBadge = false,
    this.settingsSubtitle,
    this.onOpenSettings,
    this.onOpenAbout,
    this.onLogout,
  });
  final bool hasUpdateBadge;
  final String? settingsSubtitle;
  final VoidCallback? onOpenSettings, onOpenAbout, onLogout;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        children: [
          ListTile(
            key: const ValueKey('me-settings'),
            leading: const Icon(Icons.settings_outlined),
            title: const Text('设置'),
            subtitle: settingsSubtitle == null
                ? null
                : Text(
                    settingsSubtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
            trailing: const Icon(Icons.chevron_right),
            onTap: onOpenSettings,
          ),
          const Divider(height: 1, indent: 16),
          ListTile(
            key: const ValueKey('me-about'),
            leading: Badge(
              isLabelVisible: hasUpdateBadge,
              child: const Icon(Icons.info_outline),
            ),
            title: const Text('关于'),
            trailing: const Icon(Icons.chevron_right),
            onTap: onOpenAbout,
          ),
          const Divider(height: 1, indent: 16),
          ListTile(
            key: const ValueKey('me-logout'),
            iconColor: scheme.error,
            textColor: scheme.error,
            leading: const Icon(Icons.logout),
            title: const Text('退出登录'),
            onTap: onLogout,
          ),
        ],
      ),
    );
  }
}
