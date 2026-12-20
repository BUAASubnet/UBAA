import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 为课堂 PPT 批量拉取与 PDF 打包创建独占临时工作目录。
Future<Directory> createClassroomSlideStagingDir() async =>
    (await getTemporaryDirectory()).createTemp('ubaa-ppt-export-');
