import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BykcCourseCategory, BykcCourseStatus, BykcCourseSubCategory;

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show BykcCourseCategory, BykcCourseStatus, BykcCourseSubCategory;

extension BykcCourseCategoryText on BykcCourseCategory {
  String get displayName => switch (this) {
    BykcCourseCategory.boya => '博雅课程',
    BykcCourseCategory.unknown => '未知分类',
  };
}

extension BykcCourseSubCategoryText on BykcCourseSubCategory {
  String get displayName => switch (this) {
    BykcCourseSubCategory.moral => '德育',
    BykcCourseSubCategory.aesthetic => '美育',
    BykcCourseSubCategory.labor => '劳动教育',
    BykcCourseSubCategory.safetyHealth => '安全健康',
    BykcCourseSubCategory.other => '其他方面',
    BykcCourseSubCategory.unknown => '未知类型',
  };
}

/// 仅包含本地课程筛选选择，不承载业务数据或动作资格。
final class BykcCourseFilters {
  factory BykcCourseFilters({
    Iterable<BykcCourseStatus> statuses = defaultStatuses,
    Iterable<String> categories = const [],
    Iterable<String> campuses = const [],
    bool hideAgendaConflicts = false,
  }) {
    final normalizedCategories = _normalize(categories);
    final allowed = BykcCourseSubCategory.values
        .where((value) => value != BykcCourseSubCategory.unknown)
        .map((value) => value.displayName)
        .toSet();
    if (!allowed.containsAll(normalizedCategories)) {
      throw ArgumentError('博雅筛选类别无效');
    }
    return BykcCourseFilters._(
      Set.unmodifiable(statuses),
      normalizedCategories,
      _normalize(campuses),
      hideAgendaConflicts,
    );
  }

  const BykcCourseFilters.defaults()
    : statuses = defaultStatuses,
      categories = const {},
      campuses = const {},
      hideAgendaConflicts = false;

  const BykcCourseFilters._(
    this.statuses,
    this.categories,
    this.campuses,
    this.hideAgendaConflicts,
  );

  static const defaultStatuses = <BykcCourseStatus>{
    BykcCourseStatus.preview,
    BykcCourseStatus.available,
    BykcCourseStatus.full,
    BykcCourseStatus.selected,
  };

  /// 空集合明确表示不限；只有缺失整个偏好才使用默认四状态。
  final Set<BykcCourseStatus> statuses;
  final Set<String> categories, campuses;
  final bool hideAgendaConflicts;

  bool get isDefault => this == const BykcCourseFilters.defaults();

  BykcCourseFilters copyWith({
    Iterable<BykcCourseStatus>? statuses,
    Iterable<String>? categories,
    Iterable<String>? campuses,
    bool? hideAgendaConflicts,
  }) => BykcCourseFilters(
    statuses: statuses ?? this.statuses,
    categories: categories ?? this.categories,
    campuses: campuses ?? this.campuses,
    hideAgendaConflicts: hideAgendaConflicts ?? this.hideAgendaConflicts,
  );

  static Set<String> _normalize(Iterable<String> values) => Set.unmodifiable(
    values.map((value) => value.trim()).where((value) => value.isNotEmpty),
  );

  @override
  bool operator ==(Object other) =>
      other is BykcCourseFilters &&
      _same(statuses, other.statuses) &&
      _same(categories, other.categories) &&
      _same(campuses, other.campuses) &&
      hideAgendaConflicts == other.hideAgendaConflicts;

  static bool _same<T>(Set<T> left, Set<T> right) =>
      left.length == right.length && left.containsAll(right);

  @override
  int get hashCode => Object.hash(
    Object.hashAllUnordered(statuses),
    Object.hashAllUnordered(categories),
    Object.hashAllUnordered(campuses),
    hideAgendaConflicts,
  );
}
