import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/feedback.dart' show UbaaFeedback;
import '../../shared/file_list/file_tile.dart' show uiFileIcon;

String? aiFileSizeLabel(int? sizeBytes, String? sizeText) {
  if (sizeBytes != null && sizeBytes >= 0) return formatByteSize(sizeBytes);
  final text = sizeText?.trim();
  return text != null && text.isNotEmpty ? text : null;
}

final class ChatFiles extends ChangeNotifier {
  static const maxCount = 4;

  List<BhpanLocalFile> items = const [];
  bool picking = false;
  int _generation = 0;

  List<BhpanLocalFile> take() {
    _generation++;
    picking = false;
    final taken = items;
    items = const [];
    notifyListeners();
    return taken;
  }

  void clearAndRelease() {
    _generation++;
    picking = false;
    final previous = items;
    items = const [];
    for (final file in previous) {
      unawaited(_safeRelease(file));
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _generation++;
    picking = false;
    for (final file in items) {
      unawaited(_safeRelease(file));
    }
    items = const [];
    super.dispose();
  }

  void remove(int index) {
    final removed = items[index];
    items = [...items]..removeAt(index);
    unawaited(_safeRelease(removed));
    notifyListeners();
  }

  Future<void> pick(BuildContext context, AiFilePicker picker) async {
    if (picking || items.length >= maxCount) return;
    final generation = _generation;
    picking = true;
    notifyListeners();
    try {
      final file = await picker();
      if (file == null) return;
      if (generation != _generation) {
        unawaited(_safeRelease(file));
        return;
      }
      if (items.any((existing) => existing.path == file.path)) {
        unawaited(_safeRelease(file));
        return;
      }
      items = [...items, file];
    } on Object catch (error) {
      if (generation != _generation || !context.mounted) return;
      final message = error is UiError
          ? error.message
          : error is AiException
          ? error.message
          : '无法读取所选文件，请检查文件访问权限';
      UbaaFeedback.showError(context, message, error);
    } finally {
      if (generation == _generation) {
        picking = false;
        notifyListeners();
      }
    }
  }

  static Future<void> _safeRelease(BhpanLocalFile file) async {
    try {
      await file.release();
    } on Object {
      // 临时句柄清理失败不阻断界面状态。
    }
  }
}

class ChatFileStrip extends StatelessWidget {
  const ChatFileStrip(this.files, {super.key});
  final ChatFiles files;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 2),
        children: [
          for (final (index, file) in files.items.indexed)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: InputChip(
                avatar: Icon(
                  uiFileIcon(file.name),
                  size: 16,
                  color: colors.primary,
                ),
                label: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: Text(
                    file.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium,
                  ),
                ),
                deleteButtonTooltipMessage: '移除文件 ${file.name}',
                onDeleted: () => files.remove(index),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
        ],
      ),
    );
  }
}
