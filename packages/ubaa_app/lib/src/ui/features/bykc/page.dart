import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../theme.dart';
import '../../write_callbacks.dart' show BykcSignStarter;
import 'agenda_conflicts.dart' show BykcAgendaContext;
import 'catalog_view.dart';
import 'chosen_view.dart';
import 'statistics.dart';

export 'catalog_view.dart' show BykcCourseWriteRunner;
export 'course_detail_page.dart'
    show BykcChosenDetailPage, BykcCourseDetailPage;
export 'profile_page.dart' show BykcProfilePage;

enum BykcTab { catalog, chosen, statistics }

/// 博雅课程类型化页面：顶部分段在“选课 / 已选 / 统计”间切换，各自直接订阅类型化槽位。
class BykcPage extends StatefulWidget {
  const BykcPage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    this.initialTab = BykcTab.catalog,
    this.visible = true,
    this.filters = const BykcCourseFilters.defaults(),
    this.onFiltersChanged,
    this.filterError,
    this.agenda,
    this.pendingCourseId,
    this.writeBusy = false,
    this.onOpenCourseDetail,
    this.onOpenChosenDetail,
    this.onWrite,
    this.onSign,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final BykcTab initialTab;
  final bool visible;
  final BykcCourseFilters filters;
  final ValueChanged<BykcCourseFilters>? onFiltersChanged;
  final String? filterError;
  final BykcAgendaContext? agenda;
  final int? pendingCourseId;
  final bool writeBusy;
  final ValueChanged<BykcCourseCatalogItem>? onOpenCourseDetail;
  final ValueChanged<BykcChosenCourse>? onOpenChosenDetail;
  final BykcCourseWriteRunner? onWrite;
  final BykcSignStarter? onSign;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<BykcPage> createState() => _BykcPageState();
}

class _BykcPageState extends State<BykcPage> {
  late BykcTab _tab = widget.initialTab;

  void _registerTabRefresh(BykcTab tab, Future<void> Function()? action) {
    if (tab != _tab) return;
    widget.onRegisterRefresh?.call(action);
  }

  void _setTabSyncSlot(BykcTab tab, ResourceSlot<dynamic>? slot) {
    if (tab != _tab) return;
    widget.onSyncSlotChanged?.call(slot);
  }

  @override
  void dispose() {
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tabs = SegmentedButton<BykcTab>(
      key: const ValueKey(('feature-tabs', FeatureId.bykc)),
      showSelectedIcon: false,
      segments: const [
        ButtonSegment<BykcTab>(value: BykcTab.catalog, label: Text('选课')),
        ButtonSegment<BykcTab>(value: BykcTab.chosen, label: Text('已选')),
        ButtonSegment<BykcTab>(value: BykcTab.statistics, label: Text('统计')),
      ],
      selected: {_tab},
      onSelectionChanged: (selection) {
        final next = selection.single;
        if (next != _tab) setState(() => _tab = next);
      },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: UbaaTheme.pageInsets(context, top: 8, bottom: 4),
          child: SizedBox(width: double.infinity, child: tabs),
        ),
        Expanded(
          child: switch (_tab) {
            BykcTab.catalog => BykcCatalogView(
              store: widget.store,
              cacheEpoch: widget.cacheEpoch,
              visible: widget.visible,
              filters: widget.filters,
              onFiltersChanged: widget.onFiltersChanged,
              filterError: widget.filterError,
              agenda: widget.agenda,
              pendingCourseId: widget.pendingCourseId,
              writeBusy: widget.writeBusy,
              onOpenCourseDetail: widget.onOpenCourseDetail,
              onWrite: widget.onWrite,
              onRegisterRefresh: (action) =>
                  _registerTabRefresh(BykcTab.catalog, action),
              onSyncSlotChanged: (slot) =>
                  _setTabSyncSlot(BykcTab.catalog, slot),
            ),
            BykcTab.chosen => BykcChosenView(
              store: widget.store,
              cacheEpoch: widget.cacheEpoch,
              pendingCourseId: widget.pendingCourseId,
              writeBusy: widget.writeBusy,
              onOpenChosenDetail: widget.onOpenChosenDetail,
              onWrite: widget.onWrite,
              onSign: widget.onSign,
              onRegisterRefresh: (action) =>
                  _registerTabRefresh(BykcTab.chosen, action),
              onSyncSlotChanged: (slot) =>
                  _setTabSyncSlot(BykcTab.chosen, slot),
            ),
            BykcTab.statistics => BykcStatisticsView(
              store: widget.store,
              cacheEpoch: widget.cacheEpoch,
              writeBusy: widget.writeBusy,
              onRegisterRefresh: (action) =>
                  _registerTabRefresh(BykcTab.statistics, action),
              onSyncSlotChanged: (slot) =>
                  _setTabSyncSlot(BykcTab.statistics, slot),
            ),
          },
        ),
      ],
    );
  }
}
