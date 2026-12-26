import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/detail_fields.dart' show DetailField;
import '../../shared/when.dart' show uiShortDateTime;
import '../../write/cgyy/hangzhou_form.dart' show uiAskHangzhouCgyyCancelReason;
import '../../write_callbacks.dart';

/// 订单卡片：直接消费 [CgyyOrder] 与 typed 取消能力。
class CgyyOrderCard extends StatefulWidget {
  const CgyyOrderCard({
    super.key,
    required this.order,
    required this.hangzhou,
    required this.writesEnabled,
    this.isDetail = false,
    this.onOpenDetail,
    this.onCancel,
    this.hangzhouCallbacks,
  });

  final CgyyOrder order;
  final bool hangzhou;
  final bool writesEnabled;
  final bool isDetail;
  final VoidCallback? onOpenDetail;
  final CgyyCancelStarter? onCancel;
  final HangzhouCgyyWriteCallbacks? hangzhouCallbacks;

  @override
  State<CgyyOrderCard> createState() => _CgyyOrderCardState();
}

class _CgyyOrderCardState extends State<CgyyOrderCard> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final order = widget.order;
    final place = [
      order.venueName,
      order.venueSpaceName ?? order.siteName,
    ].whereType<String>().where((s) => s.trim().isNotEmpty).join(' / ');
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
        order.statusText(hangzhou: widget.hangzhou),
        style: theme.textTheme.bodyMedium?.copyWith(
          fontWeight: FontWeight.w500,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
    final information = _orderInformation(theme, order);
    final cancelAction = widget.hangzhou
        ? null
        : order.cancelAction(writesEnabled: widget.writesEnabled);
    final beijingCancel =
        cancelAction != null && cancelAction.hasCanonicalTarget
        ? cancelAction
        : null;
    final hangzhouCancel = widget.hangzhou
        ? order.hangzhouCancelAction(writesEnabled: widget.writesEnabled)
        : null;
    final buttons = <Widget>[
      if (!widget.isDetail &&
          !widget.hangzhou &&
          order.id > 0 &&
          widget.onOpenDetail != null)
        TextButton(onPressed: widget.onOpenDetail, child: const Text('查看详情')),
      if (beijingCancel != null && widget.onCancel != null)
        TextButton(
          onPressed: widget.writesEnabled
              ? () => widget.onCancel!(beijingCancel)
              : null,
          style: TextButton.styleFrom(foregroundColor: theme.colorScheme.error),
          child: const Text('取消预约'),
        ),
      if (hangzhouCancel != null && widget.hangzhouCallbacks != null)
        _hangzhouCancelButton(
          context,
          hangzhouCancel,
          widget.hangzhouCallbacks!,
        ),
    ];
    final actions = Wrap(
      alignment: WrapAlignment.end,
      spacing: 4,
      runSpacing: 4,
      children: buttons,
    );
    final detailFields = widget.isDetail
        ? uiCgyyOrderFields(order, hangzhou: widget.hangzhou)
        : const <(String, String)>[];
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
                if (widget.isDetail) ...[
                  const SizedBox(height: 12),
                  for (final (label, value) in detailFields)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: DetailField(label: label, value: value),
                    ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _hangzhouCancelButton(
    BuildContext context,
    HangzhouCgyyCancelAction action,
    HangzhouCgyyWriteCallbacks callbacks,
  ) {
    final original = widget.order;
    return TextButton(
      onPressed: !widget.writesEnabled
          ? null
          : () async {
              final reason = await uiAskHangzhouCgyyCancelReason(context);
              if (mounted &&
                  reason != null &&
                  widget.writesEnabled &&
                  identical(original, widget.order) &&
                  identical(callbacks, widget.hangzhouCallbacks)) {
                await callbacks.cancel(action, reason);
              }
            },
      style: TextButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.error,
      ),
      child: const Text('取消预约'),
    );
  }

  Widget _orderInformation(ThemeData theme, CgyyOrder order) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const SizedBox(height: 8),
      Text(uiCgyyOrderWhen(order), style: theme.textTheme.bodyMedium),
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
String uiCgyyOrderWhen(CgyyOrder order) {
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

List<(String, String)> uiCgyyOrderFields(
  CgyyOrder order, {
  required bool hangzhou,
}) {
  final fields = <(String, String)>[];
  void add(String label, String? value) {
    final trimmed = value?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      fields.add((label, trimmed));
    }
  }

  if (hangzhou) {
    add('场馆', order.venueName);
    add('日期', order.reservationDateDetail ?? order.reservationDate);
    add('开始', order.reservationStartDate);
    add('结束', order.reservationEndDate);
    add('用途', order.purposeTypeName);
    add('订单状态', order.statusText(hangzhou: true));
    add('审核状态', order.checkStatusText);
    return fields;
  }
  add('订单编号', '${order.id}');
  add('校区', order.campusName);
  add('日期', order.reservationDateDetail ?? order.reservationDate);
  add('开始', order.reservationStartDate);
  add('结束', order.reservationEndDate);
  add('用途', order.purposeTypeName);
  if (order.joinerNum != null) add('参与人数', '${order.joinerNum}');
  add('订单状态', order.orderStatus?.toString());
  add('审核状态', order.checkStatus?.toString());
  add('订单状态说明', order.statusText());
  add('审核状态说明', order.checkStatusText);
  return fields;
}

List<String> uiCgyyOrderSearchValues(
  CgyyOrder order, {
  required bool hangzhou,
}) => <String>[
  '${order.id}',
  ?order.theme,
  ?order.venueName,
  ?order.venueSpaceName,
  ?order.siteName,
  ?order.campusName,
  ?order.reservationDate,
  ?order.reservationDateDetail,
  ?order.reservationStartDate,
  ?order.reservationEndDate,
  ?order.purposeTypeName,
  order.statusText(hangzhou: hangzhou),
  ?order.checkStatusText,
];
