import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../common/detail_fields.dart' show FeatureDetailCard;
import '../../common/detail_paging.dart';
import '../../shared/infinite_scroll.dart';
import '../../shared/loading.dart' show LoadingGlyph;
import '../../shared/refresh.dart' show RefreshViewport;
import '../../shared/when.dart' show uiCampusNow, uiParseCampusTime;
import '../../theme.dart';
import 'agenda_conflicts.dart' show BykcCourseWrite;
import 'chosen_card.dart';
import 'course_card.dart';
import 'detail_access.dart';
import 'display.dart';
import 'section.dart';
import 'statistics.dart';
import 'supplement.dart';

part 'detail_actions.dart';
part 'detail_cards.dart';

class BykcDetailList extends StatefulWidget {
  const BykcDetailList({
    required this.details,
    this.access = const BykcDetailAccess(),
    this.writesEnabled = true,
    this.filter = '',
    this.conflictIds = const {},
    this.endReached = false,
    this.paging = const FeatureDetailPaging(),
    this.query,
    this.onQuery,
    this.onNavigate,
    this.onWrite,
  });

  final List<FeatureDetail> details;
  final BykcDetailAccess access;
  final bool writesEnabled;
  final String filter;
  final Set<int> conflictIds;
  final bool endReached;
  final FeatureDetailPaging paging;
  final FeatureQuery? query;
  final Future<void> Function(FeatureQuery)? onQuery;
  final Future<void> Function(FeatureReadNavigation)? onNavigate;
  final BykcCourseWrite? onWrite;

  @override
  State<BykcDetailList> createState() => _BykcDetailListState();
}

class _BykcDetailListState extends State<BykcDetailList> {
  Timer? _bykcTimer;
  DateTime _bykcCheckedAt = uiCampusNow();
  bool _bykcRefreshing = false;

  @override
  void initState() {
    super.initState();
    _syncBykcTimer();
  }

  // 已选详情与已选列表都按签到时间边界重新读取，资格始终由 Core 在线判定。
  bool get _watchesBykcSignTime =>
      widget.access.chosenDetail ||
      widget.query?.view == FeatureQueryView.bykcChosenCourses;

  void _syncBykcTimer() {
    if (!_watchesBykcSignTime || widget.onQuery == null) {
      _bykcTimer?.cancel();
      _bykcTimer = null;
      return;
    }
    _bykcTimer ??= Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(_refreshBykcTimeBoundary());
    });
  }

  Future<void> _refreshBykcTimeBoundary() async {
    if (!_watchesBykcSignTime ||
        !widget.writesEnabled ||
        widget.onQuery == null ||
        _bykcRefreshing ||
        !TickerMode.of(context))
      return;
    // 上游签到时间是北京时间文本，与校园墙上时间比较，不随设备时区偏移。
    final now = uiCampusNow();
    final previous = _bykcCheckedAt;
    _bykcCheckedAt = now;
    for (final detail in widget.details) {
      if (detail.presentation case BykcChosenPresentation course) {
        if (!detail.actions.whereType<BykcSignAction>().any(
          (action) => action.courseId == course.courseId,
        ))
          continue;
        bool crossed(String? raw, bool end) {
          final date = uiParseCampusTime(raw);
          if (date == null) return false;
          bool reached(DateTime time) =>
              end ? time.isAfter(date) : !time.isBefore(date);
          return reached(previous) != reached(now);
        }

        if (crossed(course.signStartDate, false) ||
            crossed(course.signEndDate, true) ||
            crossed(course.signOutStartDate, false) ||
            crossed(course.signOutEndDate, true)) {
          _bykcRefreshing = true;
          try {
            await widget.onQuery!(
              widget.access.chosenDetail
                  ? FeatureQuery(
                      view: FeatureQueryView.bykcChosenCourses,
                      courseId: '${course.courseId}',
                    )
                  : widget.query!,
            );
          } finally {
            _bykcRefreshing = false;
          }
          return;
        }
      }
    }
  }

  @override
  void dispose() {
    _bykcTimer?.cancel();
    super.dispose();
  }

  int _filterGeneration = 0;

  @override
  void didUpdateWidget(covariant BykcDetailList oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncBykcTimer();
    final before = oldWidget.access.filters;
    final after = widget.access.filters;
    if (oldWidget.filter != widget.filter ||
        !setEquals(before.statuses, after.statuses) ||
        !setEquals(before.categories, after.categories) ||
        !setEquals(before.campuses, after.campuses)) {
      _filterGeneration++;
    }
  }

  List<FeatureDetail> _filterDetails() {
    final query = widget.filter.trim().toLowerCase();
    final filters = widget.access.filters;
    return widget.details
        .where((detail) {
          if (detail.presentation case BykcCoursePresentation course
              when !course.isDetail) {
            if (widget.conflictIds.contains(course.id) ||
                !uiMatchesBykcFilters(
                  course,
                  filters.statuses,
                  filters.categories,
                  filters.campuses,
                )) {
              return false;
            }
          }
          if (query.isEmpty) return true;
          final values = [
            detail.title,
            ...uiBykcSearchValues(detail.presentation),
            ?detail.subtitle,
            for (final field in detail.fields) ...[field.label, field.value],
          ];
          return values.any((value) => value.toLowerCase().contains(query));
        })
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final details = _filterDetails();
    final paging = widget.paging;
    return Column(
      children: [
        Expanded(
          child: InfiniteScroll(
            onLoadMore: paging.onLoadMore,
            loading: paging.loading,
            error: paging.error,
            hasMore: paging.hasMore,
            child: KeyedSubtree(
              key: ValueKey((paging.generation, _filterGeneration)),
              child: _buildResults(context, details),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildResults(BuildContext context, List<FeatureDetail> details) {
    if (uiIsBykcStatistics(FeatureId.bykc, widget.details)) {
      return BykcStatisticsContent(
        total: widget.details
            .map((detail) => detail.presentation)
            .whereType<BykcStatisticsPresentation>()
            .single,
        details: details,
      );
    }
    if (details.isEmpty) {
      return RefreshViewport(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.query?.view != FeatureQueryView.summary
                    ? '没有匹配的详情'
                    : !widget.endReached
                    ? '已加载内容中没有匹配项'
                    : widget.details.isEmpty
                    ? '暂无课程'
                    : '没有匹配的课程',
              ),
              if (widget.endReached) const _BykcListEnd(),
            ],
          ),
        ),
      );
    }
    return ListView.separated(
      padding: UbaaTheme.pageInsets(context, top: 8),
      itemCount: details.length + (widget.endReached ? 1 : 0),
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (context, index) => index == details.length
          ? const _BykcListEnd()
          : _buildRow(context, details[index]),
    );
  }

  Widget _buildRow(BuildContext context, FeatureDetail detail) {
    final access = widget.access;
    final pending = access.pendingCourseId != null;
    if (detail.presentation case BykcCoursePresentation course) {
      if (course.isDetail) return _bykcCourseDetails(context, detail, course);
      final navigation = detail.readNavigation;
      final navigate = widget.onNavigate;
      return BykcCourseCard(
        course: course,
        action: _bykcListAction(
          detail,
          course.id,
          selected: course.selected == true,
          full: uiBykcDisplayStatus(course) == BykcCourseStatus.full,
        ),
        onTap: pending || navigation == null || navigate == null
            ? null
            : () => navigate(navigation),
      );
    }
    if (detail.presentation case BykcChosenPresentation course) {
      if (access.chosenDetail)
        return _bykcChosenDetails(context, detail, course);
      final open = access.openChosen;
      return BykcChosenCard(
        course: course,
        action: _bykcChosenCardAction(detail, course.courseId),
        onTap: pending || open == null ? null : () => open(detail),
      );
    }
    final select = detail.action<BykcSelectAction>();
    final deselect = detail.action<BykcDeselectAction>();
    final signIn = _bykcSignAction(detail, BykcSignKind.signIn);
    final signOut = _bykcSignAction(detail, BykcSignKind.signOut);
    return FeatureDetailCard(
      detail: detail,
      actions: [
        ..._bykcCourseWriteFields(
          context,
          _courseId(detail),
          select,
          deselect,
          select?.eligibility == ActionEligibility.allowed,
          deselect?.eligibility == ActionEligibility.allowed,
        ),
        ..._bykcSignWriteFields(
          context,
          signIn,
          signOut,
          signIn?.eligibility == ActionEligibility.allowed,
          signOut?.eligibility == ActionEligibility.allowed,
        ),
      ],
    );
  }
}

class _BykcListEnd extends StatelessWidget {
  const _BykcListEnd();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 24),
    child: Row(
      children: [
        const Expanded(child: Divider()),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            '没有更多课程',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const Expanded(child: Divider()),
      ],
    ),
  );
}
