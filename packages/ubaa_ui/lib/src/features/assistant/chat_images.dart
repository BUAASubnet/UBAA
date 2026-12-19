import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

final class ChatImages extends ChangeNotifier {
  List<AiImageAttachment> items = const [];
  bool picking = false;
  int _generation = 0;

  void clear() {
    _generation++;
    picking = false;
    items = const [];
  }

  @override
  void dispose() {
    clear();
    super.dispose();
  }

  void remove(int index) {
    items = [...items]..removeAt(index);
    notifyListeners();
  }

  Future<void> pick(BuildContext context, AiImagePicker picker) async {
    if (picking || items.length >= AiImageAttachment.maxCount) return;
    final generation = _generation;
    picking = true;
    notifyListeners();
    try {
      final image = await picker();
      if (generation != _generation || image == null) return;
      final total = items.fold(
        image.bytes.length,
        (sum, item) => sum + item.bytes.length,
      );
      if (total > AiImageAttachment.maxTotalBytes) {
        throw const AiException('每轮图片合计不能超过 10 MiB');
      }
      items = [...items, image];
    } on Object catch (error) {
      if (generation != _generation || !context.mounted) return;
      final message = error is AiException
          ? error.message
          : '无法读取图片，请检查权限并选择不超过 12 MiB 的图片';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (generation == _generation) {
        picking = false;
        notifyListeners();
      }
    }
  }
}

class ChatImageStrip extends StatelessWidget {
  const ChatImageStrip(this.images, this.unsupported, {super.key});
  final ChatImages images;
  final bool unsupported;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 60,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              for (final (index, image) in images.items.indexed)
                Stack(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 8, right: 14),
                      child: Image.memory(
                        image.bytes,
                        width: 48,
                        height: 48,
                        fit: BoxFit.cover,
                        cacheWidth: 144,
                      ),
                    ),
                    Positioned(
                      right: 0,
                      top: 0,
                      child: IconButton.filledTonal(
                        tooltip: '移除图片 ${index + 1}',
                        iconSize: 16,
                        visualDensity: VisualDensity.compact,
                        onPressed: () => images.remove(index),
                        icon: const Icon(Icons.close),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
        Text('图片将发给所选模型，请确认不含密码或敏感证件', style: theme.textTheme.bodySmall),
        if (unsupported)
          Text(
            '当前模型不支持图片输入，请切换支持视觉的模型或移除图片',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
      ],
    );
  }
}
