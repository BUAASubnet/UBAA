import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show NetworkAssetBundle;
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart'
    show GalleryImageSaveException, GalleryImageSaveFailure;

import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../../theme.dart';
import 'display.dart' show BykcInfoLine, uiBykcDate;
import 'section.dart' show BykcSection;

/// 经由 Core 路由拉取博雅站内图片字节（兼容 Direct 与 WebVPN）。
typedef BykcCourseImageLoader = Future<BykcCourseImage> Function(String src);

/// 将图片字节保存到系统相册或本地文件；返回 `true` 表示保存成功，`false` 表示用户取消。
typedef BykcCourseImageSaver =
    Future<bool> Function(Uint8List bytes, String name);

final _bykcBaseUrl = Uri.parse('https://bykc.buaa.edu.cn/');
final _safeFileNameChars = RegExp(r'[^A-Za-z0-9._-]');

bool isBykcRoutedImageUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  return uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.toLowerCase() == 'bykc.buaa.edu.cn' &&
      uri.path == '/sscv/viewImage' &&
      (uri.queryParameters['file']?.trim().isNotEmpty ?? false);
}

String bykcSuggestedImageFileName({
  required int courseId,
  required String src,
  String? contentType,
}) {
  final uri = Uri.tryParse(src);
  final rawName = switch (uri) {
    null => '',
    _ when uri.scheme == 'data' => '',
    _ =>
      (uri.queryParameters['file']?.trim().isNotEmpty == true
                  ? uri.queryParameters['file']!
                  : uri.path)
              .split('/')
              .where((s) => s.trim().isNotEmpty)
              .lastOrNull ??
          '',
  };
  final lowerName = rawName.toLowerCase();
  final ext = switch (contentType?.toLowerCase()) {
    'image/jpeg' || 'image/jpg' => 'jpg',
    'image/webp' => 'webp',
    'image/gif' => 'gif',
    'image/png' => 'png',
    _ when lowerName.endsWith('.jpg') || lowerName.endsWith('.jpeg') => 'jpg',
    _ when lowerName.endsWith('.webp') => 'webp',
    _ when lowerName.endsWith('.gif') => 'gif',
    _ => 'png',
  };
  final stripped = _stripKnownImageExtension(
    rawName.replaceAll(_safeFileNameChars, '_'),
  ).replaceAll(RegExp(r'^_+|_+$'), '');
  if (stripped.isNotEmpty && stripped.length <= 64) {
    return '$stripped.$ext';
  }
  return courseId > 0 ? 'bykc-$courseId.$ext' : 'bykc-course.$ext';
}

String _stripKnownImageExtension(String name) {
  final lower = name.toLowerCase();
  for (final suffix in const ['.png', '.jpg', '.jpeg', '.webp', '.gif']) {
    if (lower.endsWith(suffix)) {
      return name.substring(0, name.length - suffix.length);
    }
  }
  return name;
}

List<Widget> uiBykcContactFields(BykcCourseFullDetail? detail) => [
  BykcInfoLine('联系人', detail?.courseContact),
  BykcInfoLine('联系电话', detail?.courseContactMobile),
  BykcInfoLine('开课单位', detail?.organizerCollegeName),
];

List<Widget> uiBykcSupplementSections(
  BykcCourseFullDetail detail, {
  BykcCourseImageLoader? onLoadImage,
  BykcCourseImageSaver? onSaveImage,
}) {
  String? audience(List<String> values) =>
      values.isEmpty ? null : values.join('、');
  final campuses = detail.course.audienceCampuses;
  final html = detail.descriptionHtml?.trim();
  final plain = detail.descriptionPlainText?.trim();
  return [
    if (html != null && html.isNotEmpty) ...[
      const SizedBox(height: 12),
      BykcSection('课程简介', [
        _BykcHtmlDescription(
          courseId: detail.course.course.id,
          html: html,
          onLoadImage: onLoadImage,
          onSaveImage: onSaveImage,
        ),
      ]),
    ] else if (plain != null && plain.isNotEmpty) ...[
      const SizedBox(height: 12),
      BykcSection('课程简介', [Text(_tidyParagraphs(plain))]),
    ],
    if (campuses.isNotEmpty ||
        detail.audienceColleges.isNotEmpty ||
        detail.audienceTerms.isNotEmpty ||
        detail.audienceGroups.isNotEmpty) ...[
      const SizedBox(height: 12),
      BykcSection('适用范围', [
        BykcInfoLine('校区', audience(campuses)),
        BykcInfoLine('学院', audience(detail.audienceColleges)),
        BykcInfoLine('年级', audience(detail.audienceTerms)),
        BykcInfoLine('人群', audience(detail.audienceGroups)),
      ]),
    ],
  ];
}

final _blankLinesPattern = RegExp(r'\n{3,}');

/// 简介原文常带全角/半角缩进和连续空行；逐行去掉首尾空白，段落之间只留一空行。
String _tidyParagraphs(String text) => text
    .split('\n')
    .map((line) => line.trim())
    .join('\n')
    .replaceAll(_blankLinesPattern, '\n\n')
    .trim();

List<Widget> uiBykcDisplaySignFields(BykcSignConfig? config) => [
  BykcInfoLine(
    '上课开放',
    config?.signStartDate == null ? null : uiBykcDate(config!.signStartDate!),
  ),
  BykcInfoLine(
    '上课截止',
    config?.signEndDate == null ? null : uiBykcDate(config!.signEndDate!),
  ),
  BykcInfoLine(
    '下课开放',
    config?.signOutStartDate == null
        ? null
        : uiBykcDate(config!.signOutStartDate!),
  ),
  BykcInfoLine(
    '下课截止',
    config?.signOutEndDate == null ? null : uiBykcDate(config!.signOutEndDate!),
  ),
  BykcInfoLine(
    '上课点',
    config == null || config.signPoints.isEmpty
        ? null
        : '${config.signPoints.length} 处',
  ),
];

class _BykcHtmlDescription extends StatefulWidget {
  const _BykcHtmlDescription({
    required this.courseId,
    required this.html,
    this.onLoadImage,
    this.onSaveImage,
  });

  final int courseId;
  final String html;
  final BykcCourseImageLoader? onLoadImage;
  final BykcCourseImageSaver? onSaveImage;

  @override
  State<_BykcHtmlDescription> createState() => _BykcHtmlDescriptionState();
}

class _BykcHtmlDescriptionState extends State<_BykcHtmlDescription> {
  final Map<String, Future<BykcCourseImage>> _routedFutures = {};
  final Map<String, BykcCourseImage> _routedImages = {};

  @override
  void dispose() {
    for (final image in _routedImages.values) {
      unawaited(
        MemoryImage(
          image.bytes,
        ).evict(cache: PaintingBinding.instance.imageCache),
      );
    }
    super.dispose();
  }

  Future<BykcCourseImage> _loadRouted(String url, {bool retry = false}) {
    if (!retry) {
      if (_routedFutures[url] case final cached?) return cached;
    }
    final loader = widget.onLoadImage;
    if (loader == null) {
      return Future<BykcCourseImage>.error(StateError('图片加载服务不可用'));
    }
    final future = loader(url).then((image) {
      _routedImages[url] = image;
      return image;
    });
    _routedFutures[url] = future;
    return future;
  }

  Future<(Uint8List bytes, String? contentType)> _readImageBytes(
    String url,
  ) async {
    if (isBykcRoutedImageUrl(url)) {
      final image = _routedImages[url] ?? await _loadRouted(url);
      return (image.bytes, image.contentType);
    }
    if (url.startsWith('data:image/')) {
      final data = Uri.parse(url).data!;
      return (data.contentAsBytes(), data.mimeType);
    }
    final uri = Uri.parse(url);
    if (uri.scheme.toLowerCase() != 'https') {
      throw const FormatException('不支持保存非 HTTPS 图片');
    }
    final data = await NetworkAssetBundle(uri).load('');
    return (data.buffer.asUint8List(), null);
  }

  Future<void> _saveUrl(BuildContext feedbackContext, String url) async {
    final saver = widget.onSaveImage;
    if (saver == null) return;
    try {
      final (bytes, contentType) = await _readImageBytes(url);
      final name = bykcSuggestedImageFileName(
        courseId: widget.courseId,
        src: url,
        contentType: contentType,
      );
      final saved = await saver(bytes, name);
      if (!feedbackContext.mounted) return;
      if (saved) {
        UbaaFeedback.show(
          feedbackContext,
          '图片已保存',
          kind: UbaaFeedbackKind.success,
        );
      }
    } on Object catch (error) {
      if (!feedbackContext.mounted) return;
      final message = switch (error) {
        GalleryImageSaveException(
          failure: GalleryImageSaveFailure.permissionDenied,
        ) =>
          '未获得相册写入权限，无法保存图片',
        GalleryImageSaveException(
          failure: GalleryImageSaveFailure.unsupported,
        ) =>
          '当前平台不支持直接保存图片',
        _ => '图片保存失败，请重试',
      };
      UbaaFeedback.showError(feedbackContext, message, error);
    }
  }

  void _openPreview(String url, String? alt) {
    final cached = _routedImages[url];
    final ImageProvider? provider;
    if (cached != null) {
      provider = MemoryImage(cached.bytes);
    } else if (url.startsWith('data:image/')) {
      final data = Uri.tryParse(url)?.data;
      provider = data == null ? null : MemoryImage(data.contentAsBytes());
    } else if (Uri.tryParse(url)?.scheme.toLowerCase() == 'https' &&
        !isBykcRoutedImageUrl(url)) {
      provider = NetworkImage(url);
    } else {
      return;
    }
    if (provider == null) return;
    unawaited(
      showDialog<void>(
        context: context,
        builder: (dialogContext) => _BykcImagePreviewDialog(
          provider: provider!,
          alt: alt,
          onSave: widget.onSaveImage == null
              ? null
              : () => _saveUrl(dialogContext, url),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => HtmlWidget(
    widget.html,
    baseUrl: _bykcBaseUrl,
    textStyle: Theme.of(context).textTheme.bodyMedium,
    // 清除上游富文本硬编码的浅色背景和深灰字体，避免暗色主题下可读性差。
    customStylesBuilder: (element) => element.attributes.containsKey('style')
        ? const {'background-color': 'transparent', 'color': 'inherit'}
        : null,
    factoryBuilder: () => _BykcHtmlWidgetFactory(
      loadRouted: _loadRouted,
      onTapImage: _openPreview,
      canSave: widget.onSaveImage != null,
    ),
  );
}

class _BykcHtmlWidgetFactory extends WidgetFactory {
  _BykcHtmlWidgetFactory({
    required this.loadRouted,
    required this.onTapImage,
    required this.canSave,
  });

  final Future<BykcCourseImage> Function(String url, {bool retry}) loadRouted;
  final void Function(String url, String? alt) onTapImage;
  final bool canSave;

  @override
  Widget? buildImage(BuildTree tree, ImageMetadata data) {
    final src = data.sources.firstOrNull;
    if (src == null) return null;
    final url = src.url;
    final alt = data.alt ?? data.title;
    if (isBykcRoutedImageUrl(url)) {
      return _RoutedBykcImage(
        key: ValueKey(url),
        alt: alt,
        load: ({bool retry = false}) => loadRouted(url, retry: retry),
        onTap: () => onTapImage(url, alt),
        canSave: canSave,
      );
    }
    // 禁止上游 HTML 访问本地 file/asset 或明文 http 外链。
    if (!url.startsWith('data:image/') &&
        Uri.tryParse(url)?.scheme.toLowerCase() != 'https') {
      return null;
    }
    final built = super.buildImageWidget(tree, src);
    if (built == null) return null;
    return _ImageCardFrame(
      canSave: canSave,
      onTap: () => onTapImage(url, alt),
      child: built,
    );
  }
}

class _RoutedBykcImage extends StatefulWidget {
  const _RoutedBykcImage({
    super.key,
    required this.load,
    required this.onTap,
    required this.canSave,
    this.alt,
  });

  final String? alt;
  final Future<BykcCourseImage> Function({bool retry}) load;
  final VoidCallback onTap;
  final bool canSave;

  @override
  State<_RoutedBykcImage> createState() => _RoutedBykcImageState();
}

class _RoutedBykcImageState extends State<_RoutedBykcImage> {
  late Future<BykcCourseImage> _future = widget.load();

  void _retry() {
    setState(() {
      _future = widget.load(retry: true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FutureBuilder<BykcCourseImage>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return Container(
            height: 160,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: .5),
              borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
            ),
            alignment: Alignment.center,
            child: const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.2),
            ),
          );
        }
        final image = snapshot.data;
        if (snapshot.hasError || image == null) {
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: .4),
              borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.broken_image_outlined,
                  size: 20,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '图片加载失败',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                TextButton(onPressed: _retry, child: const Text('重试')),
              ],
            ),
          );
        }
        return _ImageCardFrame(
          canSave: widget.canSave,
          onTap: widget.onTap,
          child: Image.memory(
            image.bytes,
            fit: BoxFit.contain,
            semanticLabel: widget.alt ?? '课程简介图片',
          ),
        );
      },
    );
  }
}

class _ImageCardFrame extends StatelessWidget {
  const _ImageCardFrame({
    required this.child,
    required this.canSave,
    required this.onTap,
  });

  final Widget child;
  final bool canSave;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: child,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              canSave ? '点击图片查看大图或保存' : '点击图片查看大图',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BykcImagePreviewDialog extends StatefulWidget {
  const _BykcImagePreviewDialog({
    required this.provider,
    this.alt,
    this.onSave,
  });

  final ImageProvider provider;
  final String? alt;
  final Future<void> Function()? onSave;

  @override
  State<_BykcImagePreviewDialog> createState() =>
      _BykcImagePreviewDialogState();
}

class _BykcImagePreviewDialogState extends State<_BykcImagePreviewDialog> {
  bool _saving = false;

  Future<void> _handleSave() async {
    final save = widget.onSave;
    if (save == null || _saving) return;
    setState(() => _saving = true);
    try {
      await save();
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Dialog.fullscreen(
      backgroundColor: Colors.black.withValues(alpha: .92),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '关闭',
                    color: Colors.white,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                  const Spacer(),
                  if (widget.onSave != null)
                    FilledButton.tonalIcon(
                      key: const ValueKey('bykc-preview-save'),
                      onPressed: _saving
                          ? null
                          : () => unawaited(_handleSave()),
                      style: FilledButton.styleFrom(
                        backgroundColor: scheme.surfaceContainerHigh,
                        foregroundColor: scheme.onSurface,
                      ),
                      icon: _saving
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.download_outlined, size: 18),
                      label: Text(_saving ? '保存中…' : '保存图片'),
                    ),
                ],
              ),
            ),
            Expanded(
              child: Center(
                child: InteractiveViewer(
                  minScale: 1,
                  maxScale: 5,
                  child: Image(
                    image: widget.provider,
                    fit: BoxFit.contain,
                    semanticLabel: widget.alt ?? '课程简介图片',
                    errorBuilder: (_, _, _) => const Text(
                      '图片无法显示',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
