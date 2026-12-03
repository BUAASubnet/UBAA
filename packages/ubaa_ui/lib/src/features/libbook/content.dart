part of 'reservation_flow.dart';

extension LibbookReservationContent on LibbookReservationFlowState {
  List<Widget> _seatSlivers(
    BuildContext context,
    List<FeatureDetail> details,
    EdgeInsets insets,
  ) {
    final seats = <FeatureDetail>[];
    final seenIds = <String>{};
    final duplicateIds = <String>{};
    for (final detail in details) {
      final p = detail.presentation;
      if (p is LibbookSeatPresentation && p.status == 1) {
        seats.add(detail);
        if (!seenIds.add(p.id)) duplicateIds.add(p.id);
      }
    }
    if (seats.isEmpty) {
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            insets.left,
            8,
            insets.right,
            insets.bottom,
          ),
          sliver: const SliverToBoxAdapter(child: Text('当前分区暂无可预约座位')),
        ),
      ];
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final crossAxisCount = MediaQuery.sizeOf(context).width >= 600 ? 8 : 5;
    final mainAxisExtent =
        64.0 *
        (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(1.0, 2.0);
    return [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(
          insets.left,
          8,
          insets.right,
          insets.bottom,
        ),
        sliver: SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            mainAxisExtent: mainAxisExtent,
            crossAxisSpacing: 6,
            mainAxisSpacing: 6,
          ),
          itemCount: seats.length,
          itemBuilder: (context, index) => _seatCard(
            context,
            theme,
            colors,
            seats[index],
            duplicateIds,
          ),
        ),
      ),
    ];
  }

  Widget _seatCard(
    BuildContext context,
    ThemeData theme,
    ColorScheme colors,
    FeatureDetail detail,
    Set<String> duplicateIds,
  ) {
    final seat = detail.presentation! as LibbookSeatPresentation;
    final target = detail.action<LibbookReserveAction>();
    final unique = !duplicateIds.contains(seat.id);
    final canSelect =
        !_busy &&
        unique &&
        widget.onReserve != null &&
        uiCanReserveSeat(target) &&
        _seatBelongsToQuery(seat, target);
    final status = target?.eligibility == ActionEligibility.denied
        ? '不可预约'
        : null;
    return Card(
      margin: EdgeInsets.zero,
      color: _selectedSeat == seat.id ? colors.primaryContainer : null,
      child: InkWell(
        onTap: canSelect ? () => _showSeatPanel(context, detail) : null,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // 有资格提示时省掉图标，保证小方块放得下。
              if (status == null)
                Icon(
                  Icons.event_seat_outlined,
                  size: 18,
                  color: canSelect ? colors.primary : colors.onSurfaceVariant,
                ),
              Text(
                seat.number.isEmpty ? seat.name : seat.number,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (status != null)
                Text(
                  status,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showSeatPanel(
    BuildContext context,
    FeatureDetail detail,
  ) async {
    final p = detail.presentation! as LibbookSeatPresentation;
    final action = detail.action<LibbookReserveAction>();
    _toggleSeat(p.id);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        _seatSheetContext = sheetContext;
        return StreamBuilder<int>(
          stream: Stream<int>.periodic(
            const Duration(seconds: 1),
            (value) => value,
          ),
          builder: (context, _) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '已选座位：${p.number}',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                Text('${p.queryDate} ${p.startTime}–${p.endTime}'),
                if (_bookingNotice case final notice?) Text('不在预约时间\n$notice'),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed:
                      !_busy &&
                          _bookingNotice == null &&
                          uiCanReserveSeat(action) &&
                          widget.onReserve != null &&
                          _seatBelongsToQuery(p, action)
                      ? () {
                          Navigator.of(sheetContext).pop();
                          widget.onReserve!(action!);
                        }
                      : null,
                  icon: const Icon(Icons.event_available),
                  label: const Text('预约此座位'),
                ),
              ],
            ),
          ),
        );
      },
    );
    _seatSheetContext = null;
    if (mounted) _change(() => _selectedSeat = null);
  }
}
