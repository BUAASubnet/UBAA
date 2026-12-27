import 'package:path/path.dart' as p;
import 'package:ubaa_app/domain.dart';

/// 点文件时直接预览的大小上限。
const bhpanPreviewLimit = 20 * 1024 * 1024;

const _previewable = {
  'pdf',
  'doc',
  'docx',
  'ppt',
  'pptx',
  'xls',
  'xlsx',
  'csv',
  'rtf',
  'key',
  'numbers',
  'pages',
  'txt',
  'md',
  'html',
  'png',
  'jpg',
  'jpeg',
  'gif',
  'heic',
  'webp',
  'bmp',
  'tiff',
  'mp4',
  'mov',
  'm4v',
  'mp3',
  'm4a',
  'wav',
  'aac',
};

/// 系统预览能打开的常见类型，仅按扩展名判断展示行为。
bool bhpanPreviewable(BhpanItem item) {
  if (item.isFolder) return false;
  final ext = p.extension(item.name).toLowerCase();
  return ext.isNotEmpty && _previewable.contains(ext.substring(1));
}
