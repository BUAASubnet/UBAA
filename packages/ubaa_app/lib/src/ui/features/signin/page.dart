import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_slot.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../common/state_panel.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../theme.dart' show UbaaTheme;
import '../../write_callbacks.dart' show SigninCallbacks, emptySigninCallbacks;
import 'course_list.dart';

enum SigninFilter { all, pending, completed }

/// 每日课程类型化页面：直接订阅 `CoreSlotId.signinToday`，基于 `ResourcePageScaffold` 组合。
class SigninPage extends StatefulWidget {
  const SigninPage({
    super.key,
    required this.slot,
    required this.onRefresh,
    this.onEnsureLoaded,
    this.signin = emptySigninCallbacks,
    this.initialFilter = SigninFilter.all,
    this.writeBusy = false,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceSlot<ReadResult<List<SigninClass>>> slot;
  final Future<void> Function() onRefresh;
  final Future<void> Function()? onEnsureLoaded;
  final SigninCallbacks signin;
  final SigninFilter initialFilter;
  final bool writeBusy;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<SigninPage> createState() => _SigninPageState();
}

class _SigninPageState extends State<SigninPage> {
  late SigninFilter _filter = widget.initialFilter;
  String _searchText = '';

  @override
  void initState() {
    super.initState();
    widget.onRegisterRefresh?.call(widget.onRefresh);
    widget.onSyncSlotChanged?.call(widget.slot);
    if (!widget.slot.value.hasData || widget.slot.isStale(clock.now())) {
      unawaited(widget.onEnsureLoaded?.call());
    }
  }

  @override
  void didUpdateWidget(covariant SigninPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.slot, widget.slot)) {
      widget.onSyncSlotChanged?.call(widget.slot);
      if (!widget.slot.value.hasData || widget.slot.isStale(clock.now())) {
        unawaited(widget.onEnsureLoaded?.call());
      }
    }
    if (oldWidget.onRefresh != widget.onRefresh) {
      widget.onRegisterRefresh?.call(widget.onRefresh);
    }
  }

  @override
  void dispose() {
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  List<SigninClass> _applyFilter(List<SigninClass> courses) {
    final query = _searchText.trim().toLowerCase();
    return courses
        .where((course) {
          final matchesTab = switch (_filter) {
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
          header: state.data?.data.isEmpty != false
              ? null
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
                      selected: {_filter},
                      onSelectionChanged: (selection) {
                        final next = selection.single;
                        if (next != _filter) setState(() => _filter = next);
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
                  action: _filter != SigninFilter.all ? '显示全部' : null,
                  onReset: _filter != SigninFilter.all
                      ? () => setState(() => _filter = SigninFilter.all)
                      : null,
                ),
              );
            }
            return SigninCourseList(
              courses: visible,
              signin: widget.signin,
              writesEnabled: writesEnabled,
            );
          },
        ),
      ),
    );
  }
}
