part of '../media.dart';

/// 扫到的原文仅用于当前签到流程；返回 null 表示用户取消。
abstract interface class PlatformQrScanner {
  Future<String?> scan();
}

enum PlatformQrScanFailure {
  unavailable,
  imageTooLarge,
  unreadableImage,
  invalidQrImage,
}

/// 只携带稳定类型，不包含二维码、系统异常或文件路径。
final class PlatformQrScanException implements Exception {
  const PlatformQrScanException(this.failure);

  final PlatformQrScanFailure failure;
}

final class UnavailableQrScanner implements PlatformQrScanner {
  const UnavailableQrScanner();

  @override
  Future<String?> scan() async =>
      throw const PlatformQrScanException(PlatformQrScanFailure.unavailable);
}

final class MemoryQrScanner implements PlatformQrScanner {
  MemoryQrScanner({String? value}) : _value = value;

  String? _value;
  int scanCount = 0;

  void setValue(String? value) => _value = value;

  @override
  Future<String?> scan() async {
    scanCount++;
    return _value;
  }
}

typedef QrImageDecoder = Future<String> Function(Uint8List bytes);

/// 与 Core 的本地解码入口使用同一个图片大小上限。
const _maxQrImageBytes = 16 * 1024 * 1024;

/// 在桌面直接打开系统文件选择器，并在本地解码图片。
final class DesktopFileQrScanner implements PlatformQrScanner {
  DesktopFileQrScanner({
    required QrImageDecoder decode,
    Future<selector.XFile?> Function()? selectFile,
  }) : _selectFile = selectFile ?? _openDesktopQrImage,
       _decode = decode;

  final Future<selector.XFile?> Function() _selectFile;
  final QrImageDecoder _decode;

  @override
  Future<String?> scan() async {
    final file = await _selectQrImage(_selectFile);
    return file == null ? null : _decodeQrFile(file, _decode);
  }
}

/// 使用系统相册选择图片，并复用桌面端的大小限制和解码流程。
final class GalleryQrScanner implements PlatformQrScanner {
  GalleryQrScanner({required QrImageDecoder decode}) : _decode = decode;

  final QrImageDecoder _decode;

  @override
  Future<String?> scan() async {
    final file = await _selectQrImage(
      () => picker_plugin.ImagePicker().pickImage(
        source: picker_plugin.ImageSource.gallery,
        requestFullMetadata: false,
      ),
    );
    if (file == null) return null;
    try {
      return await _decodeQrFile(file, _decode);
    } finally {
      await _releasePluginPhoto(file);
    }
  }
}

Future<selector.XFile?> _openDesktopQrImage() => selector.openFile(
  acceptedTypeGroups: const [
    selector.XTypeGroup(
      label: 'PNG 或 JPEG 图片',
      extensions: ['png', 'jpg', 'jpeg'],
      mimeTypes: ['image/png', 'image/jpeg'],
      uniformTypeIdentifiers: ['public.png', 'public.jpeg'],
    ),
  ],
  confirmButtonText: '选择图片',
);

Future<selector.XFile?> _selectQrImage(
  Future<selector.XFile?> Function() select,
) async {
  try {
    return await select();
  } on Object {
    throw const PlatformQrScanException(PlatformQrScanFailure.unavailable);
  }
}

Future<String> _decodeQrFile(selector.XFile file, QrImageDecoder decode) async {
  final contents = typed.BytesBuilder(copy: false);
  const tooLarge = PlatformQrScanException(PlatformQrScanFailure.imageTooLarge);
  try {
    if (await file.length() > _maxQrImageBytes) throw tooLarge;
    await for (final chunk in file.openRead()) {
      if (contents.length + chunk.length > _maxQrImageBytes) throw tooLarge;
      contents.add(chunk);
    }
  } on PlatformQrScanException {
    rethrow;
  } on Object {
    throw const PlatformQrScanException(PlatformQrScanFailure.unreadableImage);
  }
  try {
    return await decode(contents.takeBytes());
  } on Object {
    throw const PlatformQrScanException(PlatformQrScanFailure.invalidQrImage);
  }
}
