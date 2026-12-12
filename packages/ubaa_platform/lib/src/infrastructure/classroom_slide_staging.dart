import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// 为课堂 PPT 批量拉取与 PDF 打包创建独占临时工作目录。
Future<Directory> createClassroomSlideStagingDir() async =>
    (await getTemporaryDirectory()).createTemp('ubaa-ppt-export-');

/// 仅向已有系统 Vision 实现的宿主提供本地识别。失败不自动改用模型。
Future<String> Function(Uint8List)? get classroomLocalOcr =>
    Platform.isIOS || Platform.isMacOS ? _recognize : null;

Future<String> _recognize(Uint8List bytes) async {
  const channel = MethodChannel('cn.edu.buaa.ubaa/classroom-ocr');
  final text = await channel.invokeMethod<String>('recognize', bytes);
  if (text == null) throw const FormatException('未取得识别结果');
  return text.trim();
}
