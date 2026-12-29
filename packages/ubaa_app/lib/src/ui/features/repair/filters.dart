part of 'view.dart';

extension _RepairFilters on _RepairViewState {
  bool _isShortRange() {
    if (_preset == _RepairRangePreset.lastYear) return false;
    if (_preset == _RepairRangePreset.thisMonth ||
        _preset == _RepairRangePreset.lastThreeMonths) {
      return true;
    }
    if (_kind == RepairKind.repair) {
      final months =
          (_repairEnd.year - _repairStart.year) * 12 +
          (_repairEnd.month - _repairStart.month) +
          1;
      return months < 12;
    }
    return _requestEnd.difference(_requestStart).inDays < 330;
  }

  String _rangeLabel() {
    if (_kind == RepairKind.repair) {
      String month(DateTime value) =>
          uiFormatIsoMonth(value).replaceAll('-', '/');
      return _repairStart == _repairEnd
          ? month(_repairStart)
          : '${month(_repairStart)}–${month(_repairEnd)}';
    }
    String date(DateTime value) => uiFormatIsoDate(value).replaceAll('-', '/');
    return '${date(_requestStart)}–${date(_requestEnd)}';
  }

  DateTime _addTwelveMonths(DateTime start) {
    final year = start.year + 1;
    final lastDay = DateTime(year, start.month + 1, 0).day;
    return DateTime(
      year,
      start.month,
      start.day > lastDay ? lastDay : start.day,
    );
  }

  Future<void> _pickRange() async {
    if (widget.connecting || _openingModal) return;
    _openingModal = true;
    final generation = _scope.value;
    final now = _day(uiCampusNow());
    final isRepair = _kind == RepairKind.repair;
    final DateTimeRange? range;
    try {
      range = await uiShowDateRangePicker(
        context,
        firstDate: DateTime(2015),
        lastDate: now,
        initialDateRange: isRepair
            ? DateTimeRange(start: _repairStart, end: _repairEnd)
            : DateTimeRange(start: _requestStart, end: _requestEnd),
        helpText: isRepair ? '选择报修月份范围' : '选择咨询诉求日期范围',
        saveText: '确定',
        builder: (_, child) =>
            UiScopeBoundary(generation: _scope, child: child!),
      );
    } finally {
      _openingModal = false;
    }
    if (!mounted || generation != _scope.value || range == null) return;
    if (isRepair) {
      _applyRepairRange(range);
    } else {
      final start = _day(range.start);
      final end = _day(range.end);
      if (end.isAfter(_addTwelveMonths(start))) {
        UbaaFeedback.showError(context, '咨询及诉求查询范围不能超过 12 个月', null);
        return;
      }
      _applyRequestRange(start, end);
    }
    _syncActiveSlot(seed: false);
    unawaited(_load(reset: true));
  }
}
