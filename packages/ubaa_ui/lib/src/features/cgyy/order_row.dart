part of 'detail_list.dart';

extension CgyyDetailOrderRows on _CgyyDetailListState {
  Widget _cgyyOrderRow(
    BuildContext context,
    FeatureDetail detail,
    CgyyOrderPresentation order,
    CgyyCancelAction? action,
  ) {
    final theme = Theme.of(context);
    final place = [
      order.venueName,
      order.venueSpaceName ?? order.siteName,
    ].whereType<String>().where((s) => s.trim().isNotEmpty).join(' / ');
    final isDetail = widget.query.view == FeatureQueryView.cgyyOrderDetail;
    final navigation = detail.readNavigation;
    final title = Text(
      place.isEmpty ? '研讨室预约' : place,
      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w500),
    );
    final status = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        order.statusText,
        style: theme.textTheme.bodyMedium?.copyWith(
          fontWeight: FontWeight.w500,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
    final information = _orderInformation(theme, order);
    final buttons = [
      if (!isDetail && navigation != null && widget.onNavigate != null)
        TextButton(
          onPressed: () => widget.onNavigate!(navigation),
          child: const Text('查看详情'),
        ),
      if (action != null && widget.onCancel != null) _cgyyCancelButton(action),
      if (_hangzhouCancelButton(detail) case final button?) button,
    ];
    final actions = Wrap(
      alignment: WrapAlignment.end,
      spacing: 4,
      runSpacing: 4,
      children: buttons,
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final horizontal =
                constraints.maxWidth >=
                560 * MediaQuery.textScalerOf(context).scale(14) / 14;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (horizontal)
                  _horizontalOrder(
                    title,
                    information,
                    status,
                    actions,
                    buttons.isNotEmpty,
                  )
                else ...[
                  title,
                  const SizedBox(height: 8),
                  status,
                  information,
                  if (buttons.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Align(alignment: Alignment.centerRight, child: actions),
                  ],
                ],
                ?_reservationSuggestion(context, order),
                if (isDetail) ...[
                  const SizedBox(height: 12),
                  for (final field in detail.fields)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: DetailField(
                        label: field.label,
                        value: field.value,
                      ),
                    ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _orderInformation(ThemeData theme, CgyyOrderPresentation order) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8),
          Text(_cgyyOrderWhen(order), style: theme.textTheme.bodyMedium),
          if (order.theme?.isNotEmpty == true)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('主题：${order.theme}'),
            ),
          if (order.purposeTypeName?.isNotEmpty == true)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '活动类型：${order.purposeTypeName}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      );

  Widget _horizontalOrder(
    Widget title,
    Widget information,
    Widget status,
    Widget actions,
    bool hasActions,
  ) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [title, information],
        ),
      ),
      const SizedBox(width: 24),
      Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: status,
          ),
          if (hasActions) ...[const SizedBox(height: 12), actions],
        ],
      ),
    ],
  );
}

/// 订单时间：「11月9日 · 20:40-22:15」。上游时段字段带房间名前缀（标题已显示），
/// 去掉前缀并补上单独给出的预约日期。
String _cgyyOrderWhen(CgyyOrderPresentation order) {
  var detail = order.reservationDateDetail?.trim() ?? '';
  final room = (order.venueSpaceName ?? order.siteName)?.trim() ?? '';
  if (room.isNotEmpty && detail.startsWith(room)) {
    detail = detail.substring(room.length).trim();
  }
  final rawDate = order.reservationDate?.trim() ?? '';
  final date = rawDate.isEmpty ? '' : uiShortDateTime(rawDate);
  if (detail.isNotEmpty) {
    return date.isEmpty || detail.contains(rawDate)
        ? detail
        : '$date · $detail';
  }
  return [
    order.reservationDate,
    order.reservationStartDate,
    order.reservationEndDate,
  ].whereType<String>().where((s) => s.isNotEmpty).join(' ');
}

// 时间段可能带房间名前缀。草稿只使用日期和时间，不传原始描述、主题或订单号。
Widget? _reservationSuggestion(
  BuildContext context,
  CgyyOrderPresentation order,
) {
  final date =
      homeParseDate(order.reservationDate ?? '') ??
      homeParseDate(order.reservationDateDetail?.trim() ?? '') ??
      homeParseDate(order.reservationStartDate ?? '');
  if (date == null) return null;
  final time = RegExp(r'\b(?:[01]?\d|2[0-3]):[0-5]\d\b');
  final detail = time
      .allMatches(order.reservationDateDetail ?? '')
      .map((m) => m[0]!)
      .toList();
  final times = detail.length == 2
      ? detail
      : [
          for (final raw in [
            order.reservationStartDate,
            order.reservationEndDate,
          ])
            if (time.firstMatch(raw ?? '') case final m?) m[0]!,
        ];
  if (times.length != 2) return null;
  return assistantSuggestion(
    context,
    '问助手如何安排预约时段',
    '研讨室预约记录的时段为北京时间 ${homeDateKey(date)} ${times.join('–')}。请帮我安排会前准备和讨论节奏，预留收尾时间。',
  );
}
