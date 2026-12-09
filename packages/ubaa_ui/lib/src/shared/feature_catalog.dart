import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

/// 界面分组及其展示顺序。
enum UiDestination {
  home('首页', Icons.home_outlined, Icons.home),
  study('学习', Icons.school_outlined, Icons.school),
  agenda('日程', Icons.event_outlined, Icons.event),
  campus('校园', Icons.apartment_outlined, Icons.apartment),
  me('我的', Icons.person_outline, Icons.person),
  settings('设置', Icons.settings_outlined, Icons.settings);

  const UiDestination(this.label, this.icon, this.selectedIcon);
  final String label;
  final IconData icon, selectedIcon;

  static final _featuresByDestination = {
    for (final destination in values)
      destination: List<FeatureId>.unmodifiable(
        _registrations.entries
            .where((entry) => entry.value.destination == destination)
            .map((entry) => entry.key),
      ),
  };

  List<FeatureId> get features => _featuresByDestination[this]!;

  static UiDestination forFeature(FeatureId feature) =>
      uiFeatureRegistration(feature).destination;
}

final class UiFeatureRegistration {
  const UiFeatureRegistration({
    required this.icon,
    required this.destination,
    required this.toolbar,
    required this.pagination,
  });

  final IconData icon;
  final UiDestination destination;
  final UiFeatureToolbar toolbar;
  final UiFeaturePagination pagination;
}

enum UiFeatureListActions { search, searchAndFilter }

final class UiFeatureToolbar {
  const UiFeatureToolbar({
    this.searchHint = '搜索课程',
    this.listActions = const {},
    this.statusViews = const {},
    this.selectTerm = false,
  });

  final String searchHint;
  final Map<FeatureQueryView, UiFeatureListActions> listActions;
  final Map<FeatureQueryView, String> statusViews;
  final bool selectTerm;
}

final class UiFeaturePagination {
  const UiFeaturePagination(this.view, {this.firstPage = 1});

  final FeatureQueryView? view;
  final int firstPage;

  bool supports(FeatureQuery? query) =>
      view == (query?.view ?? FeatureQueryView.summary);
}

UiFeatureRegistration uiFeatureRegistration(FeatureId feature) =>
    _registrations[feature]!;

IconData uiFeatureIcon(FeatureId feature) =>
    uiFeatureRegistration(feature).icon;

const _assignmentToolbar = UiFeatureToolbar(
  searchHint: '搜索课程名称或作业标题',
  listActions: {
    FeatureQueryView.summary: UiFeatureListActions.searchAndFilter,
    FeatureQueryView.judgeBatchDetails: UiFeatureListActions.search,
  },
);
const _noPagination = UiFeaturePagination(null);

// 分组入口沿表中顺序展示。四项界面配置都显式登记。
final _registrations = _validateRegistrations(const {
  FeatureId.schedule: UiFeatureRegistration(
    icon: Icons.calendar_today,
    destination: UiDestination.study,
    toolbar: UiFeatureToolbar(selectTerm: true),
    pagination: _noPagination,
  ),
  FeatureId.signin: UiFeatureRegistration(
    icon: Icons.how_to_reg,
    destination: UiDestination.study,
    toolbar: UiFeatureToolbar(
      statusViews: {
        FeatureQueryView.summary: '全部',
        FeatureQueryView.signinPending: '未上课',
        FeatureQueryView.signinCompleted: '已上课',
      },
    ),
    pagination: _noPagination,
  ),
  FeatureId.spoc: UiFeatureRegistration(
    icon: Icons.assignment_turned_in,
    destination: UiDestination.study,
    toolbar: _assignmentToolbar,
    pagination: _noPagination,
  ),
  FeatureId.judge: UiFeatureRegistration(
    icon: Icons.code,
    destination: UiDestination.study,
    toolbar: _assignmentToolbar,
    pagination: _noPagination,
  ),
  FeatureId.bykc: UiFeatureRegistration(
    icon: Icons.school,
    destination: UiDestination.study,
    toolbar: UiFeatureToolbar(
      searchHint: '搜索课程、教师或地点',
      listActions: {
        FeatureQueryView.summary: UiFeatureListActions.searchAndFilter,
        FeatureQueryView.bykcChosenCourses: UiFeatureListActions.search,
      },
    ),
    pagination: UiFeaturePagination(FeatureQueryView.summary),
  ),
  FeatureId.exam: UiFeatureRegistration(
    icon: Icons.assignment_outlined,
    destination: UiDestination.study,
    toolbar: UiFeatureToolbar(
      searchHint: '搜索课程或考场',
      statusViews: {
        FeatureQueryView.summary: '全部',
        FeatureQueryView.examArranged: '已安排',
        FeatureQueryView.examNotArranged: '未安排',
      },
    ),
    pagination: _noPagination,
  ),
  FeatureId.grades: UiFeatureRegistration(
    icon: Icons.grade,
    destination: UiDestination.study,
    toolbar: UiFeatureToolbar(
      searchHint: '搜索课程名称',
      statusViews: {
        FeatureQueryView.summary: '全部',
        FeatureQueryView.gradesScored: '已出成绩',
        FeatureQueryView.gradesMissing: '待出成绩',
      },
    ),
    pagination: _noPagination,
  ),
  FeatureId.evaluation: UiFeatureRegistration(
    icon: Icons.rate_review_outlined,
    destination: UiDestination.study,
    toolbar: UiFeatureToolbar(
      searchHint: '搜索课程或教师',
      statusViews: {
        FeatureQueryView.summary: '全部',
        FeatureQueryView.evaluationPending: '待评课程',
      },
    ),
    pagination: _noPagination,
  ),
  FeatureId.classroom: UiFeatureRegistration(
    icon: Icons.meeting_room,
    destination: UiDestination.campus,
    toolbar: UiFeatureToolbar(
      searchHint: '搜索教学楼或教室',
      listActions: {FeatureQueryView.summary: UiFeatureListActions.search},
    ),
    pagination: _noPagination,
  ),
  FeatureId.libbook: UiFeatureRegistration(
    icon: Icons.event_seat,
    destination: UiDestination.campus,
    toolbar: UiFeatureToolbar(
      searchHint: '搜索场馆或座位',
      listActions: {
        FeatureQueryView.libbookBookings: UiFeatureListActions.search,
      },
    ),
    pagination: UiFeaturePagination(FeatureQueryView.libbookBookings),
  ),
  FeatureId.cgyy: UiFeatureRegistration(
    icon: Icons.groups_outlined,
    destination: UiDestination.campus,
    toolbar: UiFeatureToolbar(
      searchHint: '搜索研讨室或日期',
      listActions: {FeatureQueryView.cgyyOrders: UiFeatureListActions.search},
    ),
    pagination: UiFeaturePagination(FeatureQueryView.cgyyOrders, firstPage: 0),
  ),
  FeatureId.hangzhouCgyy: UiFeatureRegistration(
    icon: Icons.stadium_outlined,
    destination: UiDestination.campus,
    toolbar: UiFeatureToolbar(
      searchHint: '搜索场馆或日期',
      listActions: {FeatureQueryView.cgyyOrders: UiFeatureListActions.search},
    ),
    pagination: UiFeaturePagination(FeatureQueryView.cgyyOrders, firstPage: 0),
  ),
  FeatureId.ygdk: UiFeatureRegistration(
    icon: Icons.wb_sunny,
    destination: UiDestination.campus,
    toolbar: UiFeatureToolbar(
      searchHint: '搜索打卡记录',
      listActions: {FeatureQueryView.ygdkRecords: UiFeatureListActions.search},
    ),
    pagination: UiFeaturePagination(FeatureQueryView.ygdkRecords),
  ),
});

Map<FeatureId, UiFeatureRegistration> _validateRegistrations(
  Map<FeatureId, UiFeatureRegistration> registrations,
) {
  for (final feature in FeatureId.values) {
    if (!registrations.containsKey(feature)) {
      throw StateError('功能 ${feature.name} 缺少界面登记');
    }
  }
  return registrations;
}
