import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../shared/dialogs/sheet.dart';
import '../../shared/text.dart' show uiNonBlank;
import '../../shared/when.dart' show uiShortDateTime, uiShortRange;
import '../../theme.dart';

List<String> uiYgdkRecordSearchValues(YgdkRecord record) => [
  '记录编号',
  '${record.recordId}',
  '图片数量',
  '${record.images.length}',
  '开始时间',
  '结束时间',
  '地点',
  '公开状态',
  record.isOpen ? '公开 已分享' : '不公开 未分享',
  ...[
    record.itemId?.toString(),
    record.itemName,
    record.startTime,
    record.endTime,
    record.place,
    record.state?.toString(),
    record.createdAt,
    record.createdAtLabel,
  ].whereType<String>(),
];

/// 列表统一为“9月9日 23:30–00:30”，跨天时两端都带日期。
String _ygdkRecordTime(YgdkRecord record) =>
    uiShortRange(uiNonBlank(record.startTime), uiNonBlank(record.endTime)) ??
    '时间待定';

class YgdkRecordCard extends StatelessWidget {
  const YgdkRecordCard(this.record, {super.key});
  final YgdkRecord record;
  @override
  Widget build(BuildContext context) {
    final p = record;
    final imageCount = p.images.length;
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showUiSheet<void>(
          context,
          builder: (context) => UiSheetBody(
            title: uiNonBlank(p.itemName) ?? '运动打卡',
            subtitle: switch (uiNonBlank(p.createdAtLabel ?? p.createdAt)) {
              // 与正文时间同一中文短日期写法。
              final submitted? => '提交于 ${uiShortDateTime(submitted)}',
              null => null,
            },
            children: [
              UiInfoRow(
                icon: Icons.schedule_outlined,
                text: _ygdkRecordTime(p),
              ),
              if (uiNonBlank(p.place) case final place?)
                UiInfoRow(icon: Icons.place_outlined, text: place),
              UiInfoRow(icon: Icons.image_outlined, text: '$imageCount 张图片'),
              UiInfoRow(
                icon: p.isOpen ? Icons.public : Icons.lock_outline,
                text: p.isOpen ? '已分享' : '未分享',
              ),
            ],
          ),
        ),
        // 紧凑三行：项目名、时间与地点、提交信息；左侧一个图标块对齐整卡。
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
                ),
                child: Icon(
                  Icons.directions_run,
                  size: 22,
                  color: theme.colorScheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.itemName ?? '运动打卡',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [_ygdkRecordTime(p), ?uiNonBlank(p.place)].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        switch (uiNonBlank(p.createdAtLabel ?? p.createdAt)) {
                          final submitted? =>
                            '提交于 ${uiShortDateTime(submitted)}',
                          null => '提交于 时间未知',
                        },
                        if (imageCount > 0) '$imageCount 张图片',
                        p.isOpen ? '已分享' : '未分享',
                      ].join(' · '),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
