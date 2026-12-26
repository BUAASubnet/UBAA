import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/filters/filter_section.dart';
import 'display.dart'
    show uiBykcActiveFilterCount, uiBykcCampusOptions, uiBykcStatusLabel;

/// 博雅课程筛选面板正文：点选即生效，“恢复默认”一次撤销全部条件。
class BykcFilterControls extends StatelessWidget {
  const BykcFilterControls({
    required this.filters,
    required this.items,
    this.onChanged,
    super.key,
  });

  final BykcCourseFilters filters;
  final Iterable<BykcCourseCatalogItem> items;
  final ValueChanged<BykcCourseFilters>? onChanged;

  @override
  Widget build(BuildContext context) {
    final activeCount = uiBykcActiveFilterCount(filters);
    void update(BykcCourseFilters next) => onChanged?.call(next);
    Set<T> toggled<T>(Set<T> values, T value, bool selected) =>
        selected ? {...values, value} : ({...values}..remove(value));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        UiFilterSection(
          title: '日程',
          chips: [
            FilterChip(
              label: const Text('隐藏与日程冲突的课程'),
              selected: filters.hideAgendaConflicts,
              onSelected: (value) =>
                  update(filters.copyWith(hideAgendaConflicts: value)),
            ),
          ],
        ),
        UiFilterSection(
          title: '课程状态',
          chips: [
            for (final status in BykcCourseStatus.values)
              FilterChip(
                label: Text(uiBykcStatusLabel(status)),
                selected: filters.statuses.contains(status),
                onSelected: (selected) => update(
                  filters.copyWith(
                    statuses: toggled(filters.statuses, status, selected),
                  ),
                ),
              ),
          ],
        ),
        UiFilterSection(
          title: '课程类别',
          chips: [
            for (final category in BykcCourseSubCategory.values.where(
              (value) => value != BykcCourseSubCategory.unknown,
            ))
              FilterChip(
                label: Text(category.displayName),
                selected: filters.categories.contains(category.displayName),
                onSelected: (selected) => update(
                  filters.copyWith(
                    categories: toggled(
                      filters.categories,
                      category.displayName,
                      selected,
                    ),
                  ),
                ),
              ),
          ],
        ),
        UiFilterSection(
          title: '适用校区',
          chips: [
            for (final campus in uiBykcCampusOptions(items, filters.campuses))
              FilterChip(
                label: Text(campus),
                selected: filters.campuses.contains(campus),
                onSelected: (selected) => update(
                  filters.copyWith(
                    campuses: toggled(filters.campuses, campus, selected),
                  ),
                ),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            '只筛选已加载的课程，向下滚动会继续加载。时间冲突依据本机已同步的日程检查。',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              onPressed: filters.statuses.isEmpty
                  ? null
                  : () => update(filters.copyWith(statuses: const {})),
              child: const Text('状态不限'),
            ),
            TextButton(
              onPressed: activeCount == 0
                  ? null
                  : () => update(const BykcCourseFilters.defaults()),
              child: const Text('恢复默认'),
            ),
          ],
        ),
      ],
    );
  }
}
