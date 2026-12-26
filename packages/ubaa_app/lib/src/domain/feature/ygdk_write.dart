import 'package:ubaa_bindings/ubaa_bindings.dart'
    show ActionEligibility, YgdkItem, YgdkOverview, YgdkTermSummary;

import '../write/actions.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        YgdkItem,
        YgdkOverview,
        YgdkRecord,
        YgdkRecordsPage,
        YgdkSubmitTarget,
        YgdkTermSummary;

extension YgdkTermSummaryX on YgdkTermSummary {
  /// 在线统计缺失学期次数时返回 null，避免与真实的 0 次混淆。
  int? get observedTermCount => termCountUnobserved ? null : termCount;
}

extension YgdkItemWriteX on YgdkItem {
  YgdkSubmitAction? submitAction({
    required bool writesEnabled,
    int? expectedClassifyId,
    bool uniqueItemId = true,
  }) {
    if (!writesEnabled || !uniqueItemId) return null;
    if (itemId <= 0 || name.trim().isEmpty) return null;
    final target = submitTarget;
    if (submitEligibility != ActionEligibility.allowed ||
        target == null ||
        target.classifyId <= 0 ||
        target.itemId <= 0 ||
        target.itemId != itemId ||
        (expectedClassifyId != null &&
            target.classifyId != expectedClassifyId)) {
      return null;
    }
    return YgdkSubmitAction(
      classifyId: target.classifyId,
      itemId: target.itemId,
      eligibility: submitEligibility,
    );
  }
}

extension YgdkOverviewWriteX on YgdkOverview {
  Map<int, int> get itemIdCounts {
    final counts = <int, int>{};
    for (final item in items) {
      counts.update(item.itemId, (count) => count + 1, ifAbsent: () => 1);
    }
    return counts;
  }

  YgdkSubmitAction? submitActionFor(
    YgdkItem item, {
    required bool writesEnabled,
    Map<int, int>? itemIdCounts,
  }) {
    if (!writesEnabled || classifyId <= 0 || classifyName.trim().isEmpty) {
      return null;
    }
    final counts = itemIdCounts ?? this.itemIdCounts;
    return item.submitAction(
      writesEnabled: true,
      expectedClassifyId: classifyId,
      uniqueItemId: counts[item.itemId] == 1,
    );
  }

  List<({YgdkItem item, YgdkSubmitAction action})> submittableItems({
    required bool writesEnabled,
  }) {
    if (!writesEnabled) return const [];
    final counts = itemIdCounts;
    final result = <({YgdkItem item, YgdkSubmitAction action})>[];
    for (final item in items) {
      final action = submitActionFor(
        item,
        writesEnabled: true,
        itemIdCounts: counts,
      );
      if (action != null) result.add((item: item, action: action));
    }
    return result;
  }
}
