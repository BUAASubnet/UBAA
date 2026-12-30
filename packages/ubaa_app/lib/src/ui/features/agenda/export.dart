part of 'view.dart';

const _agendaSaveUnavailable = '当前平台暂不能保存日历文件';

extension AgendaFileExport on AgendaViewState {
  Future<void> export() async {
    if (busy || !available) return;
    final token = generation.value;
    final rawEnd = to.subtract(const Duration(days: 1));
    final initialEnd = rawEnd.isBefore(from) ? from : rawEnd;
    var selectedRange = DateTimeRange(
      start: DateTime(from.year, from.month, from.day),
      end: DateTime(initialEnd.year, initialEnd.month, initialEnd.day),
    );
    var includeCompleted = false;
    var deadlinesAsEvents = true;

    final choice =
        await showUiSheet<
          ({DateTimeRange range, bool includeCompleted, bool deadlinesAsEvents})
        >(
          context,
          builder: (sheet) => bound(
            StatefulBuilder(
              builder: (sheetContext, refresh) {
                final theme = Theme.of(sheetContext);
                final colors = theme.colorScheme;
                final rangeText =
                    '${agendaDate(selectedRange.start)} 至 ${agendaDate(selectedRange.end)}';
                return UiSheetBody(
                  title: '导出日历',
                  primaryAction: FilledButton.icon(
                    key: const ValueKey('agenda-export-confirm'),
                    onPressed: () => Navigator.pop(sheet, (
                      range: selectedRange,
                      includeCompleted: includeCompleted,
                      deadlinesAsEvents: deadlinesAsEvents,
                    )),
                    icon: const Icon(Icons.ios_share, size: 18),
                    label: const Text('导出 .ics'),
                  ),
                  children: [
                    Material(
                      color: UbaaTheme.insetFill(colors),
                      borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: const ValueKey('agenda-export-date-range'),
                        onTap: () async {
                          final picked = await uiShowDateRangePicker(
                            sheetContext,
                            firstDate: DateTime(2000),
                            lastDate: DateTime(2100),
                            initialDateRange: selectedRange,
                            helpText: '选择日历导出日期范围',
                            builder: (_, child) => bound(child!),
                          );
                          if (!sheetContext.mounted ||
                              !current(token) ||
                              picked == null) {
                            return;
                          }
                          refresh(() => selectedRange = picked);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.date_range_outlined,
                                size: 20,
                                color: colors.onSurfaceVariant,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '日期范围',
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(
                                            color: colors.onSurfaceVariant,
                                          ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      rangeText,
                                      style: theme.textTheme.bodyLarge,
                                    ),
                                  ],
                                ),
                              ),
                              Icon(
                                Icons.chevron_right,
                                size: 20,
                                color: colors.onSurfaceVariant,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile.adaptive(
                      key: const ValueKey('agenda-export-deadlines-as-events'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('截止事项转为日程事件'),
                      subtitle: const Text(
                        '兼容 Google Calendar 和 Outlook，按截止前 30 分钟生成',
                      ),
                      value: deadlinesAsEvents,
                      onChanged: (value) =>
                          refresh(() => deadlinesAsEvents = value),
                    ),
                    SwitchListTile.adaptive(
                      key: const ValueKey('agenda-export-include-completed'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('包含已完成事项'),
                      value: includeCompleted,
                      onChanged: (value) =>
                          refresh(() => includeCompleted = value),
                    ),
                    const SizedBox(height: 4),
                    UiInfoRow(
                      icon: Icons.info_outline,
                      text: widget.term.trim().isEmpty
                          ? '还没有学期信息，只导出所选日期内你添加的日程。'
                          : '导出未加密的 .ics 文件，可导入 Google Calendar、Outlook 或系统日历。',
                    ),
                  ],
                );
              },
            ),
          ),
        );
    if (!current(token) || choice == null) return;
    update(() => busy = true);
    try {
      final value = await service.exportIcs(
        query(
          start: choice.range.start,
          end: DateTime(
            choice.range.end.year,
            choice.range.end.month,
            choice.range.end.day + 1,
          ),
          hidden: false,
        ),
        includeCompleted: choice.includeCompleted,
        deadlinesAsEvents: choice.deadlinesAsEvents,
      );
      if (!mounted || !current(token)) return;
      final saver = widget.onSaveFile;
      if (saver == null) {
        UbaaFeedback.show(
          context,
          _agendaSaveUnavailable,
          kind: UbaaFeedbackKind.error,
        );
        return;
      }
      final saved = await saver(
        value,
        'UBAA-${agendaDate(choice.range.start)}-${agendaDate(choice.range.end)}.ics',
        () => current(token),
      );
      if (!mounted || !current(token)) return;
      final message = switch (saved) {
        AgendaFileResult.saved =>
          '日历文件已保存 · ${value.exportedCount} 项${value.skippedUnknownTimeCount == 0 ? '' : '，${value.skippedUnknownTimeCount} 项时间未定，未导出'}',
        AgendaFileResult.cancelled => '已取消保存',
        AgendaFileResult.superseded ||
        AgendaFileResult.savedBeforeScopeChange => null,
      };
      if (message != null) UbaaFeedback.show(context, message);
    } on Object catch (error) {
      if (mounted && current(token)) {
        UbaaFeedback.show(
          context,
          error is UiError && error.code == UbaaErrorCode.unsupported
              ? _agendaSaveUnavailable
              : '保存失败，请检查存储权限后重试',
          kind: UbaaFeedbackKind.error,
        );
      }
    } finally {
      if (mounted) update(() => busy = false);
    }
  }
}
