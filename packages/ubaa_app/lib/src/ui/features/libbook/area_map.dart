import 'package:flutter/material.dart';
import '../../shared/dialogs/sheet.dart' show showUiSheet, uiInSheetDialog;
import '../../shared/image_viewer.dart' show UiZoomController, UiZoomableImage;

// 冻结LibBookReserveScreen的资源白名单；不以相似编号推断另一张地图。
const _libraryMapIds = {
  '6',
  '8',
  '16',
  '18',
  '19',
  '20',
  '21',
  '22',
  '23',
  '24',
  '25',
  '26',
  '27',
  '28',
  '29',
  '52',
  '53',
  '63',
  '64',
  '65',
  '67',
  '68',
  '69',
  '71',
  '72',
  '73',
  '82',
  '83',
  '117',
};

class LibraryMapControl extends StatelessWidget {
  const LibraryMapControl({required this.areaId, required this.areaName});
  final String areaId;
  final String areaName;
  @override
  Widget build(BuildContext context) {
    final available = _libraryMapIds.contains(areaId);
    // 没有平面图时不显示不可用的按钮和说明。
    if (!available) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerLeft,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextButton.icon(
            onPressed: !available
                ? null
                : () => _showAreaMapSheet(context, areaId, areaName),
            icon: const Icon(Icons.map_outlined),
            label: const Text('查看座位分布'),
          ),
        ],
      ),
    );
  }
}

/// 关闭整面拖动：否则在放大的地图上纵向平移会被当成下拉关闭。点外面或返回键关闭。
Future<void> _showAreaMapSheet(
  BuildContext context,
  String areaId,
  String areaName,
) {
  final height = MediaQuery.sizeOf(context).height * .9;
  return showUiSheet<void>(
    context,
    enableDrag: false,
    dialogWidth: 960,
    builder: (_) => SizedBox(
      height: height,
      child: _LibraryAreaMap(areaId: areaId, areaName: areaName),
    ),
  );
}

class _LibraryAreaMap extends StatefulWidget {
  const _LibraryAreaMap({required this.areaId, required this.areaName});
  final String areaId;
  final String areaName;
  @override
  State<_LibraryAreaMap> createState() => _LibraryAreaMapState();
}

class _LibraryAreaMapState extends State<_LibraryAreaMap> {
  final _zoom = UiZoomController();

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        24,
        0,
        24,
        16 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.areaName.isEmpty ? '座位分布' : widget.areaName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              IconButton(
                tooltip: '缩小',
                onPressed: () => _zoom.zoomBy(0.5),
                icon: const Icon(Icons.zoom_out),
              ),
              IconButton(
                tooltip: '放大',
                onPressed: () => _zoom.zoomBy(2),
                icon: const Icon(Icons.zoom_in),
              ),
              TextButton(onPressed: _zoom.reset, child: const Text('重置')),
              // 对话框形式补上关闭，与其他对话框一致。
              if (uiInSheetDialog(context))
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.maybePop(context),
                  icon: const Icon(Icons.close),
                ),
            ],
          ),
          Text(
            '静态示意图，颜色不代表座位可用状态',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: UiZoomableImage(
              controller: _zoom,
              maxScale: 5,
              fillViewport: true,
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
              child: Image.asset(
                'assets/libbook_maps/area_${widget.areaId}.webp',
                package: 'ubaa_app',
                fit: BoxFit.contain,
                semanticLabel: '静态座位分布图',
              ),
            ),
          ),
        ],
      ),
    );
  }
}
