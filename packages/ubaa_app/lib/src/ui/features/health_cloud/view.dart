import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/error_card.dart' show FriendlyErrorCard;
import '../../common/state_panel.dart';
import '../../shared/app_bar_slot.dart'
    show UiUtilitySyncScope, UiUtilitySyncState;
import '../../shared/loading.dart' show LoadingPlaceholder;
import '../../shared/refresh.dart' show PullToRefresh;
import '../../shared/sync_status.dart' show uiIsTouchPlatform;
import 'events.dart';
import 'measurements.dart';
import 'switches.dart';

const healthCloudTitle = '健康云';
const healthCloudAssets = 'assets/health_cloud';

class HealthCloudView extends StatefulWidget {
  const HealthCloudView({super.key, required this.read});

  final ReadHealthCloud? read;

  @override
  State<HealthCloudView> createState() => _HealthCloudViewState();
}

class _HealthCloudViewState extends State<HealthCloudView> {
  static const _syncKey = 'health_cloud';
  HealthCloudPage? _page;
  String? _year;
  int _request = 0;
  bool _showEvents = false;
  bool _loading = true;
  bool _pulling = false;
  UiError? _issue;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load());
    });
  }

  @override
  void deactivate() {
    UiUtilitySyncScope.publish(context, _syncKey, null);
    super.deactivate();
  }

  Future<void> _refresh() => _load();

  Future<void> _load({String? year, bool pulling = false}) async {
    final read = widget.read;
    final request = ++_request;
    setState(() {
      _year = year ?? _year;
      _loading = true;
      _issue = null;
      _pulling = pulling;
    });
    try {
      if (read == null) {
        throw const UiError(
          code: UbaaErrorCode.authenticationRequired,
          title: '请登录后查看体测成绩',
          message: '请登录后查看体测成绩',
        );
      }
      final result = await read(_year);
      if (!mounted || request != _request) return;
      final page = result.data;
      setState(() {
        _page = page;
        _year = page.selectedYear;
      });
    } on Object catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _issue = error is UiError
            ? error
            : const UiError(
                code: UbaaErrorCode.internalError,
                title: '体测成绩读取失败',
                message: '暂时无法读取体测成绩，请稍后重试',
              );
      });
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  Widget _buildReportBody(HealthCloudReport report, double viewportHeight) {
    return _showEvents
        ? HealthCloudEvents(
            key: ObjectKey(report),
            report: report,
            viewportHeight: viewportHeight,
          )
        : HealthCloudMeasurements(
            key: ObjectKey(report),
            report: report,
            viewportHeight: viewportHeight,
          );
  }

  Widget _buildYearHeader(
    List<HealthCloudYear> years,
    double inset, {
    required bool showInlineRefresh,
  }) => Padding(
    padding: EdgeInsets.symmetric(horizontal: inset),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 660),
        child: Row(
          children: [
            if (showInlineRefresh) const SizedBox(width: 42),
            Expanded(
              child: HealthCloudSwitch(
                items: [
                  for (final year in years)
                    ('${year.year}年', Text('${year.year}', maxLines: 1)),
                ],
                selected: years.indexWhere((year) => year.key == _year),
                onSelected: (index) => unawaited(_load(year: years[index].key)),
              ),
            ),
            if (showInlineRefresh)
              SizedBox(
                width: 42,
                child: IconButton(
                  tooltip: '刷新体测成绩',
                  onPressed: _loading ? null : _load,
                  icon: const Icon(Icons.refresh, size: 20),
                ),
              ),
          ],
        ),
      ),
    ),
  );

  Widget _buildBottomSwitch(BuildContext context) => SafeArea(
    top: false,
    minimum: const EdgeInsets.fromLTRB(12, 4, 12, 8),
    child: Center(
      child: HealthCloudSwitch(
        iconsOnly: true,
        items: [
          for (final (file, label) in const [
            ('measure', '身体指标'),
            ('events', '运动成绩'),
          ])
            (
              label,
              Image.asset(
                '$healthCloudAssets/$file.webp',
                package: 'ubaa_app',
                width: 29,
                height: 29,
                color: Theme.of(context).colorScheme.primary,
                colorBlendMode: BlendMode.srcIn,
                excludeFromSemantics: true,
              ),
            ),
        ],
        selected: _showEvents ? 1 : 0,
        onSelected: (index) {
          final events = index == 1;
          if (_showEvents == events) return;
          setState(() => _showEvents = events);
          if (_page == null) unawaited(_load());
        },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final hasScope = UiUtilitySyncScope.hasScope(context);
    if (hasScope) {
      UiUtilitySyncScope.publish(
        context,
        _syncKey,
        widget.read == null
            ? null
            : UiUtilitySyncState(
                onRefresh: _refresh,
                busy: _loading && !_pulling,
                refreshTooltip: '刷新体测成绩',
              ),
      );
    }
    final showInlineRefresh = !uiIsTouchPlatform(context) && !hasScope;
    return LayoutBuilder(
      builder: (context, constraints) {
        final page = _page;
        final report = page?.report;
        final initialLoading = _loading && page == null;
        final inset = (constraints.maxWidth * .035).clamp(10.0, 30.0);
        return Column(
          children: [
            if (page?.years case final years? when years.isNotEmpty)
              _buildYearHeader(
                years,
                inset,
                showInlineRefresh: showInlineRefresh,
              ),
            if (_loading && !initialLoading && !_pulling && !hasScope)
              const LoadingPlaceholder(compact: true),
            Expanded(
              child: initialLoading
                  ? const Align(
                      alignment: Alignment.topCenter,
                      child: LoadingPlaceholder(
                        key: ValueKey('health-loading'),
                      ),
                    )
                  : PullToRefresh(
                      enabled: !_loading,
                      onRefresh: () => _load(pulling: true),
                      child: LayoutBuilder(
                        builder: (context, viewport) => ListView(
                          key: PageStorageKey(_showEvents),
                          padding: EdgeInsets.fromLTRB(inset, 12, inset, 8),
                          children: [
                            if (_issue case final issue?)
                              FriendlyErrorCard(
                                key: const ValueKey('health-error'),
                                error: issue,
                                allowManualRetry: true,
                                onRetry: _load,
                              ),
                            if (report != null) ...[
                              if (page?.selectedYear != _year)
                                const Text(
                                  '以下为切换年度前的成绩',
                                  textAlign: TextAlign.center,
                                ),
                              Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 900,
                                  ),
                                  child: _buildReportBody(
                                    report,
                                    viewport.maxHeight,
                                  ),
                                ),
                              ),
                            ] else if (!_loading && _issue == null)
                              const UiStatePanel(
                                key: ValueKey('health-empty'),
                                icon: Icons.fitness_center_outlined,
                                title: '该年度暂无体测成绩',
                              ),
                          ],
                        ),
                      ),
                    ),
            ),
            if (!initialLoading) _buildBottomSwitch(context),
          ],
        );
      },
    );
  }
}
