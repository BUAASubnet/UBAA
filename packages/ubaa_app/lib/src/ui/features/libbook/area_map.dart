import 'package:flutter/material.dart';
import '../../shared/dialogs/sheet.dart' show showUiSheet, uiInSheetDialog;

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
  final _transform = TransformationController();
  Size _viewport = Size.zero;
  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _reset() => _transform.value = Matrix4.identity();
  void _zoom(double factor) {
    final scale = (_transform.value.getMaxScaleOnAxis() * factor).clamp(
      1.0,
      5.0,
    );
    if (scale <= 1) {
      _reset();
      return;
    }
    _transform.value = Matrix4.diagonal3Values(scale, scale, 1)
      ..setEntry(0, 3, _viewport.width * (1 - scale) / 2)
      ..setEntry(1, 3, _viewport.height * (1 - scale) / 2);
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
                onPressed: () => _zoom(0.5),
                icon: const Icon(Icons.zoom_out),
              ),
              IconButton(
                tooltip: '放大',
                onPressed: () => _zoom(2),
                icon: const Icon(Icons.zoom_in),
              ),
              TextButton(onPressed: _reset, child: const Text('重置')),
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
            child: LayoutBuilder(
              builder: (context, constraints) {
                _viewport = constraints.biggest;
                return ColoredBox(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  child: InteractiveViewer(
                    transformationController: _transform,
                    minScale: 1,
                    maxScale: 5,
                    trackpadScrollCausesScale: true,
                    onInteractionEnd: (_) {
                      if (_transform.value.getMaxScaleOnAxis() <= 1.001)
                        _reset();
                    },
                    child: SizedBox(
                      width: constraints.maxWidth,
                      height: constraints.maxHeight,
                      child: Image.asset(
                        'assets/libbook_maps/area_${widget.areaId}.webp',
                        package: 'ubaa_app',
                        fit: BoxFit.contain,
                        semanticLabel: '静态座位分布图',
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
