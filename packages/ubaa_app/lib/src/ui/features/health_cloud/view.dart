import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/error_card.dart' show FriendlyErrorCard;
import '../../common/slot_visibility_scope.dart';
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
  const HealthCloudView({
    super.key,
    required this.read,
    this.scopeKey,
    this.connecting = false,
    this.store,
  });

  final ReadHealthCloud? read;
  final Object? scopeKey;
  final bool connecting;
  final ResourceStore? store;

  @override
  State<HealthCloudView> createState() => _HealthCloudViewState();
}

class _HealthCloudViewState extends State<HealthCloudView> {
  static const _syncKey = 'health_cloud';
  final _pages = <String?, HealthCloudPage>{};
  HealthCloudPage? _page;
  String? _year;
  int _request = 0;
  bool _showEvents = false;
  bool _loading = true;
  bool _pulling = false;
  UiError? _issue;
  ResourceSlot<ReadResult<HealthCloudPage>>? _activeSlot;

  DateTime Function() _nowReader() =>
      widget.store?.currentTimestamp ?? DateTime.now;

  ResourceSlot<ReadResult<HealthCloudPage>>? _slotFor(String? year) => widget
      .store
      ?.dynamicSlot<ReadResult<HealthCloudPage>>(HealthCloudKey(year: year));

  HealthCloudPage? _cachedPage(String? year) =>
      _slotFor(year)?.value.data?.data ?? _pages[year];

  void _onSlotChanged() {
    if (!mounted) return;
    final slot = _activeSlot;
    if (slot == null || slot.isDisposed) return;
    final data = slot.value.data?.data;
    if (data != null && !identical(data, _page)) {
      _pages[_year] = data;
      if (data.selectedYear case final selectedYear?
          when selectedYear.isNotEmpty) {
        _pages[selectedYear] = data;
      }
      setState(() {
        _page = data;
        _year = data.selectedYear ?? _year;
      });
    }
  }

  void _attachSlot(ResourceSlot<ReadResult<HealthCloudPage>>? next) {
    if (!identical(_activeSlot, next)) {
      _activeSlot?.removeListener(_onSlotChanged);
      _activeSlot = next;
      _activeSlot?.addListener(_onSlotChanged);
    }
  }

  void _seedInitial() {
    final nullSlot = _slotFor(null);
    final nullData = nullSlot?.value.data?.data ?? _pages[null];
    if (nullData == null) {
      _attachSlot(nullSlot);
      return;
    }
    final selectedYear = nullData.selectedYear;
    if (selectedYear != null && selectedYear.isNotEmpty) {
      final yearSlot = _slotFor(selectedYear);
      final yearData = yearSlot?.value.data?.data ?? _pages[selectedYear];
      if (yearSlot != null && yearSlot.value.hasData && yearData != null) {
        _attachSlot(yearSlot);
        _page = yearData;
        _year = yearData.selectedYear ?? selectedYear;
        return;
      }
      if (yearData != null) {
        _attachSlot(yearSlot ?? nullSlot);
        _page = yearData;
        _year = yearData.selectedYear ?? selectedYear;
        return;
      }
    }
    _attachSlot(nullSlot);
    _page = nullData;
    _year = nullData.selectedYear;
  }

  @override
  void initState() {
    super.initState();
    _seedInitial();
    if (widget.connecting) {
      _loading = _page == null;
    } else {
      final slot = _activeSlot;
      final fresh =
          slot != null &&
          !slot.isDisposed &&
          slot.value.hasData &&
          !slot.isStale(_nowReader()());
      _loading = !fresh;
      if (!fresh) {
        unawaited(_fetch(year: _year, pulling: false, forceRefresh: false));
      }
    }
  }

  @override
  void didUpdateWidget(covariant HealthCloudView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final scopeChanged = oldWidget.scopeKey != widget.scopeKey;
    final readerChanged = oldWidget.read != widget.read;
    final storeChanged = !identical(oldWidget.store, widget.store);
    final reconnected = oldWidget.connecting && !widget.connecting;
    if (!scopeChanged && !readerChanged && !storeChanged && !reconnected) {
      return;
    }
    final sameAccount = widget.scopeKey != null && !scopeChanged;
    _request++;
    _issue = null;
    _pulling = false;
    if (!sameAccount || storeChanged) {
      _pages.clear();
      _page = null;
      _year = null;
      _seedInitial();
    }
    if (widget.connecting) {
      _loading = _page == null;
      return;
    }
    final slot = _activeSlot ?? _slotFor(_year);
    _attachSlot(slot);
    final fresh =
        slot != null &&
        !slot.isDisposed &&
        slot.value.hasData &&
        !slot.isStale(_nowReader()());
    if (fresh) {
      _loading = false;
      _page = slot.value.data?.data ?? _page;
    } else {
      _loading = true;
      unawaited(_fetch(year: _year, pulling: false, forceRefresh: false));
    }
  }

  @override
  void deactivate() {
    UiUtilitySyncScope.publish(context, _syncKey, null);
    super.deactivate();
  }

  @override
  void dispose() {
    _request++;
    _activeSlot?.removeListener(_onSlotChanged);
    super.dispose();
  }

  Future<void> _refresh() => _load(forceRefresh: true);

  Future<void> _load({
    String? year,
    bool pulling = false,
    bool forceRefresh = false,
  }) {
    final targetYear = year ?? _year;
    final slot = _slotFor(targetYear);
    _attachSlot(slot);
    final cached = _cachedPage(targetYear);
    final fresh =
        slot != null &&
        !slot.isDisposed &&
        slot.value.hasData &&
        !forceRefresh &&
        !slot.isStale(_nowReader()());
    if (fresh) {
      _request++;
      final cachedPage = slot.value.data?.data ?? cached;
      setState(() {
        _year = targetYear;
        if (cachedPage != null) {
          _page = cachedPage;
        }
        _loading = false;
        _issue = null;
        _pulling = false;
      });
      return Future.value();
    }
    setState(() {
      _year = targetYear;
      if (cached != null) {
        _page = cached;
      }
      _loading = true;
      _issue = null;
      _pulling = pulling;
    });
    return _fetch(
      year: targetYear,
      pulling: pulling,
      forceRefresh: forceRefresh,
    );
  }

  Future<void> _fetch({
    required String? year,
    required bool pulling,
    required bool forceRefresh,
  }) async {
    final read = widget.read;
    final request = ++_request;
    try {
      if (read == null) {
        throw const UiError(
          code: UbaaErrorCode.authenticationRequired,
          title: '请登录后查看体测成绩',
          message: '请登录后查看体测成绩',
        );
      }
      final store = widget.store;
      final key = HealthCloudKey(year: year);
      final slot = _slotFor(year);
      final HealthCloudPage page;
      if (store != null && slot != null && !slot.isDisposed) {
        if (store.activeBridgeClient != null) {
          await store.refreshDynamicSlot<ReadResult<HealthCloudPage>>(
            key,
            userInitiated: forceRefresh,
            forceRefresh: forceRefresh,
            supersedeInFlight: true,
          );
        } else {
          final now = store.currentTimestamp;
          await slot.load(
            fetcher: (_) => read(year),
            userInitiated: forceRefresh,
            now: now,
            forceRefresh: forceRefresh,
            supersedeInFlight: true,
          );
        }
        if (!mounted || request != _request) return;
        if (slot.value.issue case final issue?) {
          setState(() => _issue = issue);
          return;
        }
        final result = slot.value.data;
        if (result == null) return;
        page = result.data;
        if (year == null) {
          if (page.selectedYear case final selectedYear?
              when selectedYear.isNotEmpty) {
            final yearSlot = _slotFor(selectedYear);
            yearSlot?.seed(
              result,
              updatedAt: slot.value.updatedAt ?? store.currentTimestamp(),
              stale: false,
              preserveNewer: true,
            );
            _pages[selectedYear] = page;
          }
        }
      } else {
        final result = await read(year);
        if (!mounted || request != _request) return;
        page = result.data;
      }
      _pages[year] = page;
      if (year != null) _pages[page.selectedYear] = page;
      setState(() {
        _page = page;
        _year = page.selectedYear;
        _issue = null;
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
                  onPressed: _loading ? null : () => _load(forceRefresh: true),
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
    final body = LayoutBuilder(
      builder: (context, constraints) {
        final page = _page;
        final report = page?.report;
        final initialLoading = (_loading || widget.connecting) && page == null;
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
                      enabled: !_loading && !widget.connecting,
                      onRefresh: () => _load(pulling: true, forceRefresh: true),
                      child: LayoutBuilder(
                        builder: (context, viewport) => ListView(
                          key: PageStorageKey(_showEvents),
                          padding: EdgeInsets.fromLTRB(inset, 12, inset, 8),
                          children: [
                            if (_issue case final issue?)
                              FriendlyErrorCard(
                                key: const ValueKey('health-error'),
                                error: issue,
                                feature: 'health_cloud',
                                allowManualRetry: true,
                                onRetry: () => _load(forceRefresh: true),
                              ),
                            if (report != null)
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
                              )
                            else if (!_loading && _issue == null)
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
    final slot = _activeSlot;
    return slot == null
        ? body
        : SlotVisibilityScope(slots: [slot], child: body);
  }
}
