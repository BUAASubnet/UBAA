import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import '../../theme.dart';

/// 文件类型图标与配色，仅按扩展名推断展示，不参与任何协议判断。
(IconData, Color) _fileTypeVisual(
  String fileName,
  bool isFolder,
  ColorScheme? colors, {
  String? extension,
}) {
  if (isFolder) return (Icons.folder_rounded, const Color(0xFFF2B53A));
  final explicit = extension?.trim().toLowerCase().replaceFirst(
    RegExp(r'^\.+'),
    '',
  );
  final String ext;
  if (explicit != null && explicit.isNotEmpty) {
    ext = explicit;
  } else {
    final rawExt = p.extension(fileName).toLowerCase();
    ext = rawExt.isEmpty ? '' : rawExt.substring(1);
  }
  return switch (ext) {
    'pdf' => (Icons.picture_as_pdf_rounded, const Color(0xFFE5483B)),
    'doc' ||
    'docx' ||
    'rtf' ||
    'odt' => (Icons.description_rounded, const Color(0xFF2B6FD6)),
    'ppt' ||
    'pptx' ||
    'key' => (Icons.slideshow_rounded, const Color(0xFFE5772E)),
    'xls' ||
    'xlsx' ||
    'csv' ||
    'numbers' => (Icons.table_chart_rounded, const Color(0xFF1E8E4E)),
    'zip' ||
    'rar' ||
    '7z' ||
    'tar' ||
    'gz' => (Icons.folder_zip_rounded, const Color(0xFF8D6E63)),
    'png' ||
    'jpg' ||
    'jpeg' ||
    'gif' ||
    'webp' ||
    'heic' ||
    'bmp' ||
    'svg' => (Icons.image_rounded, const Color(0xFF8E5CD9)),
    'mp4' ||
    'mov' ||
    'mkv' ||
    'avi' ||
    'webm' => (Icons.movie_rounded, const Color(0xFFD6336C)),
    'mp3' ||
    'wav' ||
    'flac' ||
    'm4a' ||
    'aac' => (Icons.audiotrack_rounded, const Color(0xFF0F9D9A)),
    'srt' => (Icons.subtitles_rounded, const Color(0xFF0F9D9A)),
    'txt' || 'md' => (
      Icons.article_rounded,
      colors?.onSurfaceVariant ?? const Color(0xFF5F6368),
    ),
    'c' ||
    'cpp' ||
    'h' ||
    'java' ||
    'py' ||
    'rs' ||
    'dart' ||
    'js' ||
    'ts' ||
    'go' ||
    'html' ||
    'json' ||
    'xml' ||
    'yaml' ||
    'yml' => (Icons.code_rounded, const Color(0xFF5B6FCB)),
    _ => (
      Icons.insert_drive_file_rounded,
      colors?.outline ?? const Color(0xFF747775),
    ),
  };
}

/// 按文件名（或显式扩展名）返回共享文件类型图标，供紧凑列表/芯片/附件行复用。
IconData uiFileIcon(String name, {bool isFolder = false, String? extension}) =>
    _fileTypeVisual(name, isFolder, null, extension: extension).$1;

class UiFileTypeIcon extends StatelessWidget {
  const UiFileTypeIcon({
    super.key,
    required this.name,
    this.isFolder = false,
    this.size = 40,
    this.bottomRight,
  });
  final String name;
  final bool isFolder;
  final double size;
  final Widget? bottomRight;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (icon, baseColor) = _fileTypeVisual(name, isFolder, colors);
    final color = UbaaTheme.category(baseColor, colors);
    final radius = BorderRadius.circular(size / 4);
    final iconWidget = Icon(icon, color: color, size: size * .6);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: .14),
        borderRadius: radius,
      ),
      child: bottomRight == null
          ? iconWidget
          : ClipRRect(
              borderRadius: radius,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  iconWidget,
                  Positioned(right: 0, bottom: 0, child: bottomRight!),
                ],
              ),
            ),
    );
  }
}

/// 文件行。桌面端：悬停显示勾选框进入多选，右键打开更多操作，⌘/Ctrl 加点击切换选中；
/// 触屏仍用长按进入多选。
class UiFileTile extends StatefulWidget {
  const UiFileTile({
    super.key,
    required this.name,
    required this.leading,
    required this.meta,
    required this.selecting,
    required this.selected,
    required this.enabled,
    required this.onTap,
    required this.onLongPress,
    required this.onMore,
    this.trailing,
    this.nameLines = 1,
    this.checkboxLabel,
  });
  final String name, meta;
  final Widget leading;
  final Widget? trailing;
  final int nameLines;
  final String? checkboxLabel;
  final bool selecting, selected, enabled;
  final VoidCallback? onTap, onMore, onLongPress;
  @override
  State<UiFileTile> createState() => _UiFileTileState();
}

class _UiFileTileState extends State<UiFileTile> {
  bool _hovering = false;

  bool get _desktop => switch (Theme.of(context).platform) {
    TargetPlatform.macOS ||
    TargetPlatform.windows ||
    TargetPlatform.linux => true,
    _ => false,
  };

  void _tap() {
    final keys = HardwareKeyboard.instance;
    // 桌面习惯：按住 ⌘/Ctrl 点击切换选中，不打开文件。
    if (_desktop &&
        widget.onLongPress != null &&
        (keys.isMetaPressed || keys.isControlPressed)) {
      widget.onLongPress!();
    } else {
      widget.onTap?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final UiFileTile(
      :name,
      :leading,
      :meta,
      :nameLines,
      :selecting,
      :selected,
      :enabled,
      :onTap,
      :onLongPress,
      :onMore,
    ) = widget;
    final showCheck =
        selecting || (_desktop && _hovering && enabled && onLongPress != null);
    final check = Checkbox(
      value: selected,
      semanticLabel: widget.checkboxLabel,
      // 未进入多选时，勾选即进入多选并选中这一项。
      onChanged: enabled && onLongPress != null
          ? (_) => selecting ? onTap?.call() : onLongPress()
          : null,
    );
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: selected
          ? colors.secondaryContainer.withValues(alpha: .6)
          : Colors.transparent,
      child: InkWell(
        onTap: enabled && (onTap != null || (_desktop && onLongPress != null))
            ? _tap
            : null,
        onLongPress: enabled ? onLongPress : null,
        onSecondaryTap: enabled && !selecting ? onMore : null,
        onHover: _desktop ? (value) => setState(() => _hovering = value) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
          child: Row(
            children: [
              // 桌面端勾选框替换文件图标位置，悬停时内容不左右跳动；触屏多选时在图标前插入。
              if (_desktop)
                showCheck
                    ? SizedBox.square(
                        dimension: 40,
                        child: Center(child: check),
                      )
                    : leading
              else ...[
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 150),
                  child: showCheck
                      ? Padding(
                          key: const ValueKey('check'),
                          padding: const EdgeInsets.only(right: 4),
                          child: check,
                        )
                      : const SizedBox(key: ValueKey('none')),
                ),
                leading,
              ],
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: nameLines,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (meta.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (!selecting && widget.trailing != null) widget.trailing!,
              if (!selecting && onMore != null)
                IconButton(
                  tooltip: '更多操作',
                  onPressed: enabled ? onMore : null,
                  icon: Icon(Icons.more_horiz, color: colors.onSurfaceVariant),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
