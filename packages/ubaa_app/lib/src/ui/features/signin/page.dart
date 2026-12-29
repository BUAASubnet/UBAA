import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../common/state_panel.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../theme.dart' show UbaaTheme;
import '../../write_callbacks.dart' show SigninCallbacks, emptySigninCallbacks;
import 'attendance_view.dart';
import 'course_list.dart';
import 'scan_button.dart';

export 'attendance_detail_page.dart'
    show SigninAttendanceDetailPage, SigninAttendanceFilter;

enum SigninTab { today, attendance }

enum SigninFilter { all, pending, completed }

/// 智慧教室签到页面：支持「今日课程」与「考勤查询」双视图，并在顶部提供独立扫码签到入口。
class SigninPage extends StatefulWidget {
  const SigninPage({
    super.key,
    required this.slot,
    required this.onRefresh,
    this.store,
    this.cacheEpoch = 0,
    this.onEnsureLoaded,
    this.signin = emptySigninCallbacks,
    this.initialFilter = SigninFilter.all,
    this.initialTab = SigninTab.today,
    this.writesEnabled = true,
    this.writeBusy = false,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceSlot<ReadResult<List<SigninClass>>> slot;
  final ResourceStore? store;
  final int cacheEpoch;
  final Future<void> Function() onRefresh;
  final Future<void> Function()? onEnsureLoaded;
  final SigninCallbacks signin;
  final SigninFilter initialFilter;
  final SigninTab initialTab;
  final bool writesEnabled;
  final bool writeBusy;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<SigninPage> createState() => _SigninPageState();
}

class _SigninPageState extends State<SigninPage> {
  late SigninTab _tab = widget.store == null
      ? SigninTab.today
      : widget.initialTab;
  late SigninFilter _filter = widget.initialFilter;

  void _registerTabRefresh(SigninTab tab, Future<void> Function()? action) {
    if (tab != _tab) return;
    widget.onRegisterRefresh?.call(action);
  }

  void _setTabSyncSlot(SigninTab tab, ResourceSlot<dynamic>? slot) {
    if (tab != _tab) return;
    widget.onSyncSlotChanged?.call(slot);
  }

  void _registerTodayRefresh(Future<void> Function()? action) =>
      _registerTabRefresh(SigninTab.today, action);

  void _setTodaySyncSlot(ResourceSlot<dynamic>? slot) =>
      _setTabSyncSlot(SigninTab.today, slot);

  void _registerAttendanceRefresh(Future<void> Function()? action) =>
      _registerTabRefresh(SigninTab.attendance, action);

  void _setAttendanceSyncSlot(ResourceSlot<dynamic>? slot) =>
      _setTabSyncSlot(SigninTab.attendance, slot);

  @override
  void didUpdateWidget(covariant SigninPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.store == null && _tab != SigninTab.today) {
      _tab = SigninTab.today;
    }
  }

  @override
  void dispose() {
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  Widget? _buildTopBar(BuildContext context) {
    final hasTabs = widget.store != null;
    final scan = widget.signin.scan;
    if (!hasTabs && scan == null) return null;

    final scanButton = scan == null
        ? null
        : SigninScanActionButton(
            onScan: scan,
            enabled: widget.writesEnabled && !widget.writeBusy,
          );

    if (!hasTabs) {
      return Padding(
        padding: UbaaTheme.pageInsets(context, top: 8, bottom: 4),
        child: Align(alignment: Alignment.centerRight, child: scanButton),
      );
    }

    final tabs = SegmentedButton<SigninTab>(
      key: const ValueKey(('feature-tabs', FeatureId.signin)),
      showSelectedIcon: false,
      segments: const [
        ButtonSegment<SigninTab>(value: SigninTab.today, label: Text('今日课程')),
        ButtonSegment<SigninTab>(
          value: SigninTab.attendance,
          label: Text('考勤查询'),
        ),
      ],
      selected: {_tab},
      onSelectionChanged: (selection) {
        final next = selection.single;
        if (next != _tab) setState(() => _tab = next);
      },
    );

    return Padding(
      padding: UbaaTheme.pageInsets(context, top: 8, bottom: 4),
      child: scanButton != null
          ? Row(
              children: [
                Expanded(child: tabs),
                const SizedBox(width: 8),
                scanButton,
              ],
            )
          : SizedBox(width: double.infinity, child: tabs),
    );
  }

  @override
  Widget build(BuildContext context) {
    final topBar = _buildTopBar(context);
    final body = _tab == SigninTab.attendance && widget.store != null
        ? SigninAttendanceView(
            store: widget.store!,
            cacheEpoch: widget.cacheEpoch,
            signin: widget.signin,
            writesEnabled: widget.writesEnabled,
            writeBusy: widget.writeBusy,
            onRegisterRefresh: _registerAttendanceRefresh,
            onSyncSlotChanged: _setAttendanceSyncSlot,
          )
        : _SigninTodayView(
            slot: widget.slot,
            onRefresh: widget.onRefresh,
            onEnsureLoaded: widget.onEnsureLoaded,
            signin: widget.signin,
            filter: _filter,
            onFilterChanged: (next) => setState(() => _filter = next),
            writesEnabled: widget.writesEnabled,
            writeBusy: widget.writeBusy,
            onRegisterRefresh: _registerTodayRefresh,
            onSyncSlotChanged: _setTodaySyncSlot,
          );

    if (topBar == null) return body;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        topBar,
        Expanded(child: body),
      ],
    );
  }
}

class _SigninTodayView extends StatefulWidget {
  const _SigninTodayView({
    required this.slot,
    required this.onRefresh,
    required this.onEnsureLoaded,
    required this.signin,
    required this.filter,
    required this.onFilterChanged,
    required this.writesEnabled,
    required this.writeBusy,
    required this.onRegisterRefresh,
    required this.onSyncSlotChanged,
  });

  final ResourceSlot<ReadResult<List<SigninClass>>> slot;
  final Future<void> Function() onRefresh;
  final Future<void> Function()? onEnsureLoaded;
  final SigninCallbacks signin;
  final SigninFilter filter;
  final ValueChanged<SigninFilter> onFilterChanged;
  final bool writesEnabled;
  final bool writeBusy;
  final ValueChanged<Future<void> Function()?> onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?> onSyncSlotChanged;

  @override
  State<_SigninTodayView> createState() => _SigninTodayViewState();
}

class _SigninTodayViewState extends State<_SigninTodayView> {
  String _searchText = '';

  @override
  void initState() {
    super.initState();
    widget.onRegisterRefresh(widget.onRefresh);
    widget.onSyncSlotChanged(widget.slot);
    if (!widget.slot.value.hasData || widget.slot.isStale(clock.now())) {
      unawaited(widget.onEnsureLoaded?.call());
    }
  }

  @override
  void didUpdateWidget(covariant _SigninTodayView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.slot, widget.slot)) {
      widget.onSyncSlotChanged(widget.slot);
      if (!widget.slot.value.hasData || widget.slot.isStale(clock.now())) {
        unawaited(widget.onEnsureLoaded?.call());
      }
    }
    if (oldWidget.onRefresh != widget.onRefresh) {
      widget.onRegisterRefresh(widget.onRefresh);
    }
  }

  @override
  void dispose() {
    widget.onRegisterRefresh(null);
    widget.onSyncSlotChanged(null);
    super.dispose();
  }

  List<SigninClass> _applyFilter(List<SigninClass> courses) {
    final query = _searchText.trim().toLowerCase();
    return courses
        .where((course) {
          final matchesTab = switch (widget.filter) {
            SigninFilter.all => true,
            SigninFilter.pending => course.signStatus == 0,
            SigninFilter.completed => course.signStatus == 1,
          };
          if (!matchesTab) return false;
          if (query.isEmpty) return true;
          return <String>[
            course.courseName,
            course.courseId,
            course.classBeginTime,
            course.classEndTime,
            if (course.signStatus != null) '${course.signStatus}',
          ].any((value) => value.toLowerCase().contains(query));
        })
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    return SlotVisibilityScope(
      slots: [widget.slot],
      child: ValueListenableBuilder<SlotState<ReadResult<List<SigninClass>>>>(
        valueListenable: widget.slot,
        builder: (context, state, _) => ResourcePageScaffold<List<SigninClass>>(
          hasWriteActions: true,
          state: state,
          isEmpty: (courses) => courses.isEmpty,
          emptyTitle: '今日没有课程',
          emptyIcon: Icons.how_to_reg_outlined,
          writeBusy: widget.writeBusy,
          searchHint: '搜索课程',
          searchMemoryKey: 'signin',
          onSearchChanged: (value) {
            if (_searchText != value) {
              setState(() => _searchText = value);
            }
          },
          onRetry: () => unawaited(widget.onRefresh()),
          onRefresh: widget.onRefresh,
          overviewBuilder: (context, courses) => courses.isEmpty
              ? const SizedBox.shrink()
              : Padding(
                  padding: UbaaTheme.pageInsets(context, top: 8, bottom: 4),
                  child: SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<SigninFilter>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment<SigninFilter>(
                          value: SigninFilter.all,
                          label: Text('全部'),
                        ),
                        ButtonSegment<SigninFilter>(
                          value: SigninFilter.pending,
                          label: Text('未签到'),
                        ),
                        ButtonSegment<SigninFilter>(
                          value: SigninFilter.completed,
                          label: Text('已签到'),
                        ),
                      ],
                      selected: {widget.filter},
                      onSelectionChanged: (selection) {
                        final next = selection.single;
                        if (next != widget.filter) {
                          widget.onFilterChanged(next);
                        }
                      },
                    ),
                  ),
                ),
          builder: (context, courses, writesEnabled) {
            final visible = _applyFilter(courses);
            if (visible.isEmpty) {
              return RefreshViewport(
                child: UiStatePanel.noMatches(
                  title: '没有匹配的课程',
                  action: widget.filter != SigninFilter.all ? '显示全部' : null,
                  onReset: widget.filter != SigninFilter.all
                      ? () => widget.onFilterChanged(SigninFilter.all)
                      : null,
                ),
              );
            }
            return SigninCourseList(
              courses: visible,
              signin: widget.signin,
              writesEnabled: writesEnabled && widget.writesEnabled,
            );
          },
        ),
      ),
    );
  }
}
