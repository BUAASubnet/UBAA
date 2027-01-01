import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:ubaa_app/domain.dart';
import 'chrome.dart';
import '../../shared/dialogs/sheet.dart';
import '../../shared/file_list/file_action_sheet.dart';
import '../../shared/when.dart' show uiCampusDateTime;

/// 条目可执行的操作；标签与图标只在这里维护。
enum BhpanAction {
  view('查看', Icons.visibility_outlined),
  download('下载', Icons.download_outlined),
  share('分享', Icons.ios_share),
  move('移动', Icons.drive_file_move_outline),
  rename('重命名', Icons.drive_file_rename_outline),
  copy('复制到', Icons.file_copy_outlined),
  saveToMine('保存到我的网盘', Icons.save_alt),
  details('详细信息', Icons.info_outline),
  revisions('历史版本', Icons.history_toggle_off),
  shareRecords('分享记录', Icons.history),
  restore('恢复', Icons.restore),
  restoreRename('自动重命名并还原', Icons.drive_file_move_rtl_outlined),
  recycle('移入回收站', Icons.delete_outline, danger: true),
  deleteForever('永久删除', Icons.delete_forever_outlined, danger: true);

  const BhpanAction(this.label, this.icon, {this.danger = false});
  final String label;
  final IconData icon;
  final bool danger;
}

/// 面板顶部最多四个快捷操作，其余操作以列表展示。
const _quick = [
  BhpanAction.download,
  BhpanAction.share,
  BhpanAction.move,
  BhpanAction.rename,
];

String bhpanTypeName(BhpanItem item) {
  if (item.isFolder) return '文件夹';
  final rawExt = p.extension(item.name).toLowerCase();
  final ext = rawExt.isEmpty ? '' : rawExt.substring(1);
  return switch (ext) {
    'pdf' => 'PDF 文档',
    'doc' || 'docx' => 'Word 文档',
    'ppt' || 'pptx' => 'PowerPoint 演示文稿',
    'xls' || 'xlsx' => 'Excel 表格',
    'csv' => 'CSV 表格',
    'zip' || 'rar' || '7z' || 'tar' || 'gz' => '压缩包',
    'png' || 'jpg' || 'jpeg' || 'gif' || 'webp' || 'heic' || 'bmp' => '图片',
    'mp4' || 'mov' || 'mkv' || 'avi' || 'webm' => '视频',
    'mp3' || 'wav' || 'flac' || 'm4a' || 'aac' => '音频',
    'txt' || 'md' => '文本',
    '' => '文件',
    _ => '${ext.toUpperCase()} 文件',
  };
}

/// 面板标题下一行：大小、修改日期与位置。
String? _sheetMeta(BhpanItem item, String? location) {
  final meta = [
    bhpanItemMeta(item),
    ?location,
  ].where((s) => s.isNotEmpty).join(' · ');
  return meta.isEmpty ? null : meta;
}

/// 条目「更多操作」：快捷操作一行，其余列表，危险操作置底并以错误色显示。
Future<BhpanAction?> bhpanActionSheet(
  BuildContext context, {
  required BhpanItem item,
  required List<BhpanAction> actions,
  required bool Function(BhpanAction) enabled,
  String? location,
  Widget Function(Widget)? boundary,
}) {
  UiFileAction<BhpanAction> map(BhpanAction action, {bool quick = false}) =>
      UiFileAction(
        value: action,
        label: action.label,
        icon: action.icon,
        quick: quick,
        danger: action.danger,
        key: ValueKey('bhpan-action-${action.name}'),
      );

  return showUiFileActions(
    context,
    name: item.name,
    meta: _sheetMeta(item, location),
    enabled: enabled,
    actions: [
      for (final action in _quick)
        if (actions.contains(action)) map(action, quick: true),
      for (final action in actions)
        if (!_quick.contains(action)) map(action),
    ],
    boundary: boundary,
  );
}

/// 详细信息：文件直接展示已知字段，文件夹另行统计内容；可附带主要操作按钮。
Future<BhpanAction?> showBhpanDetails(
  BuildContext context, {
  required BhpanItem item,
  String? location,
  Future<BhpanSize> Function()? folderSize,
  List<BhpanAction> primary = const [],
  bool Function(BhpanAction)? enabled,
  Widget Function(Widget)? boundary,
}) => showUiSheet<BhpanAction>(
  context,
  builder: (context) {
    final sheet = _DetailsSheet(
      item: item,
      location: location,
      folderSize: item.isFolder ? folderSize : null,
      primary: primary,
      enabled: enabled ?? (_) => true,
    );
    return boundary == null ? sheet : boundary(sheet);
  },
);

class _DetailsSheet extends StatefulWidget {
  const _DetailsSheet({
    required this.item,
    required this.location,
    required this.folderSize,
    required this.primary,
    required this.enabled,
  });
  final BhpanItem item;
  final String? location;
  final Future<BhpanSize> Function()? folderSize;
  final List<BhpanAction> primary;
  final bool Function(BhpanAction) enabled;
  @override
  State<_DetailsSheet> createState() => _DetailsSheetState();
}

class _DetailsSheetState extends State<_DetailsSheet> {
  late final Future<BhpanSize>? _size = widget.folderSize?.call();

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    VoidCallback? pick(BhpanAction a) =>
        widget.enabled(a) ? () => Navigator.pop(context, a) : null;
    final first = widget.primary.firstOrNull;
    return UiSheetBody(
      title: item.name,
      subtitle: bhpanTypeName(item),
      children: [
        if (!item.isFolder && item.bytes != null)
          UiInfoRow(icon: Icons.data_usage, text: formatByteSize(item.bytes!)),
        if (_size case final size?)
          FutureBuilder<BhpanSize>(
            future: size,
            builder: (context, snap) {
              if (!snap.hasData) {
                return UiInfoRow(
                  icon: Icons.folder_copy_outlined,
                  text: snap.hasError ? '暂时无法统计' : '正在统计内容…',
                );
              }
              final data = snap.data!;
              final recycle = data.recycleBytes;
              final recycleText = recycle != null && recycle > 0
                  ? '（含回收站 ${formatByteSize(recycle)}）'
                  : '';
              return UiInfoRow(
                icon: Icons.folder_copy_outlined,
                text:
                    '${data.folders} 个文件夹、${data.files} 个文件，共 ${formatByteSize(data.bytes)}$recycleText',
              );
            },
          ),
        if (item.modifiedAtTime != null)
          UiInfoRow(
            icon: Icons.update,
            text: '修改于 ${uiCampusDateTime(item.modifiedAtTime!)}',
          ),
        if (item.createdAtTime != null)
          UiInfoRow(
            icon: Icons.event_outlined,
            text: '创建于 ${uiCampusDateTime(item.createdAtTime!)}',
          ),
        if (widget.location case final location?)
          UiInfoRow(icon: Icons.folder_outlined, text: location),
      ],
      primaryAction: first == null
          ? null
          : FilledButton.icon(
              onPressed: pick(first),
              icon: Icon(first.icon),
              label: Text(first.label),
            ),
      actions: [
        for (final a in widget.primary.skip(1))
          OutlinedButton.icon(
            onPressed: pick(a),
            icon: Icon(a.icon),
            label: Text(a.label),
          ),
      ],
    );
  }
}
