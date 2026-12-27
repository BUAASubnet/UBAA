final _invalidFileNameChars = RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f]');
final _edgeDotsAndSpaces = RegExp(r'^[. ]+|[. ]+$');
final _windowsReservedDeviceName = RegExp(
  r'^(CON|PRN|AUX|NUL|COM[0-9¹²³]|LPT[0-9¹²³])(?:\.|$)',
  caseSensitive: false,
);

/// 清洗跨平台（含 Windows）安全文件名，保留合理回退名。
String sanitizeFileName(String name, {String fallback = '文件'}) {
  var safe = name
      .replaceAll(_invalidFileNameChars, '_')
      .trim()
      .replaceAll(_edgeDotsAndSpaces, '');
  if (safe.isEmpty) safe = fallback;
  if (_windowsReservedDeviceName.hasMatch(safe)) {
    safe = '_$safe';
  }
  return safe;
}
