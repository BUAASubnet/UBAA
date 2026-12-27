import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/ui/shared/file_list/file_tile.dart'
    show uiFileIcon;

void main() {
  test('显式 extension 去掉前导点后直接命中对应图标', () {
    expect(uiFileIcon('未命名附件', extension: 'pdf'), Icons.picture_as_pdf_rounded);
    expect(uiFileIcon('未命名附件', extension: 'zip'), Icons.folder_zip_rounded);
    expect(uiFileIcon('未命名附件', extension: '.docx'), Icons.description_rounded);
    expect(
      uiFileIcon('未命名附件', extension: ' .PDF '),
      Icons.picture_as_pdf_rounded,
    );
  });

  test('空白或无效 extension 回退到文件名推断，目录始终返回文件夹图标', () {
    expect(
      uiFileIcon('作业说明.pdf', extension: '   '),
      Icons.picture_as_pdf_rounded,
    );
    expect(uiFileIcon('归档.zip', extension: '.'), Icons.folder_zip_rounded);
    expect(
      uiFileIcon('任意名称', isFolder: true, extension: 'pdf'),
      Icons.folder_rounded,
    );
  });
}
