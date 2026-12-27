import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../theme.dart';

final _cmSuffixPattern = RegExp(r'\s*(?:厘米|cm)$', caseSensitive: false);

class HealthCloudEvents extends StatelessWidget {
  const HealthCloudEvents({
    super.key,
    required this.report,
    required this.viewportHeight,
  });
  final HealthCloudReport report;
  final double viewportHeight;

  HealthCloudEvent _event(List<String> names, {String? fallbackTitle}) {
    final matches = report.events.where((event) => names.contains(event.name));
    return matches.where((event) => event.result != null).firstOrNull ??
        matches.firstOrNull ??
        HealthCloudEvent(name: fallbackTitle ?? names.join(' / '));
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final textHeight = MediaQuery.textScalerOf(context).scale(14);
      final gridWidth = math.min(constraints.maxWidth, 700.0);
      final gap = (gridWidth * .034).clamp(10.0, 20.0);
      final columns = gridWidth >= math.max(268, textHeight * 18) ? 2 : 1;
      final width = (gridWidth - gap * (columns - 1)) / columns;
      final height = ((viewportHeight - 20 - gap) / 2).clamp(96.0, 132.0);
      return Center(
        child: SizedBox(
          width: gridWidth,
          child: Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final (names, fallbackTitle) in const [
                (['1000米跑', '800米跑'], null),
                (['50米跑'], null),
                (['立定跳远'], null),
                (['引体向上', '1分钟仰卧起坐', '仰卧起坐'], '引体向上 / 仰卧起坐'),
              ])
                SizedBox(
                  width: width,
                  child: _EventCard(
                    event: _event(names, fallbackTitle: fallbackTitle),
                    minHeight: height,
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _EventCard extends StatelessWidget {
  const _EventCard({required this.event, required this.minHeight});
  final HealthCloudEvent event;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final status = event.status;
    final (background, foreground, label) = switch (status) {
      HealthCloudGrade.pass => (
        UbaaTheme.success(colors),
        colors.surface,
        '及格',
      ),
      HealthCloudGrade.fail => (colors.error, colors.onError, '不及格'),
      HealthCloudGrade.missing => (colors.secondary, colors.onSecondary, '缺项'),
      HealthCloudGrade.unknown => (
        colors.surfaceContainerHighest,
        colors.onSurfaceVariant,
        '未评分',
      ),
    };
    final points = event.score;
    final badge = switch ((status, points)) {
      (HealthCloudGrade.missing, _) => '缺',
      (_, null) => '—',
      (_, final double points) =>
        '${points == points.roundToDouble() ? points.toInt() : points}',
    };
    final rawResult = status == HealthCloudGrade.missing ? null : event.result;
    final result = switch ((event.name, rawResult)) {
      (_, null) => '—',
      ('50米跑', final String value) when value.endsWith('秒') =>
        '${value.substring(0, value.length - 1)}″',
      (_, final String value) => value.replaceFirst(_cmSuffixPattern, 'cm'),
    };
    final badgeSize = (minHeight * .30).clamp(34.0, 42.0);
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: LayoutBuilder(
          builder: (context, constraints) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        14,
                        12,
                        8,
                        0,
                      ),
                      child: Text(
                        event.name,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 10, end: 10),
                    child: Semantics(
                      label:
                          points == null || status == HealthCloudGrade.missing
                          ? label
                          : '$label，$badge 分',
                      excludeSemantics: true,
                      child: Container(
                        constraints: BoxConstraints(
                          minWidth: badgeSize,
                          minHeight: badgeSize,
                        ),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: background,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Text(
                          badge,
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: foreground,
                            fontSize: badgeSize * .42,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                  14,
                  8,
                  10,
                  (minHeight * .14).clamp(12.0, 18.0),
                ),
                child: Text(
                  result,
                  semanticsLabel: event.name == '50米跑' ? rawResult : null,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    color: rawResult == null
                        ? colors.onSurfaceVariant
                        : colors.primary,
                    fontSize: (constraints.maxWidth * .12).clamp(24.0, 34.0),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
