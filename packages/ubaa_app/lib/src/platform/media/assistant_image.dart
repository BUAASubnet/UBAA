part of '../media.dart';

abstract interface class AssistantImagePicker implements PlatformPhotoPicker {
  Future<AiImageAttachment?> pickAssistantImage();
}

Future<AiImageAttachment> _assistantImage(selector.XFile file) async {
  final bytes = await _readPhotoBytes(file, 12 * 1024 * 1024);
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  final int width, height;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    width = descriptor.width;
    height = descriptor.height;
    if (width <= 0 || height <= 0 || width * height > 25000000) {
      throw const AiException('图片像素过多，请选择不超过 2500 万像素的图片');
    }
  } finally {
    descriptor?.dispose();
    buffer.dispose();
  }
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: width >= height && width > 1568 ? 1568 : null,
    targetHeight: height > width && height > 1568 ? 1568 : null,
  );
  ui.Image? image;
  try {
    image = (await codec.getNextFrame()).image;
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    if (png == null || png.lengthInBytes > AiImageAttachment.maxBytes) {
      throw const AiException('图片处理后超过 4 MiB，请裁剪后再试');
    }
    return AiImageAttachment(
      bytes: png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      width: image.width,
      height: image.height,
    );
  } finally {
    image?.dispose();
    codec.dispose();
  }
}
