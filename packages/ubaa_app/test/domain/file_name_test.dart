import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';

void main() {
  group('sanitizeFileName', () {
    test('替换 Windows 非法字符与控制字符', () {
      expect(
        sanitizeFileName('课程:第1讲<a/b\\c|d?*e>\x01\x7f.pdf'),
        '课程_第1讲_a_b_c_d__e___.pdf',
      );
    });

    test('处理 Windows 保留设备名（含大小写与扩展名）', () {
      expect(sanitizeFileName('CON'), '_CON');
      expect(sanitizeFileName('nul.txt'), '_nul.txt');
      expect(sanitizeFileName('Prn.pdf'), '_Prn.pdf');
      expect(sanitizeFileName('COM1.log'), '_COM1.log');
      expect(sanitizeFileName('LPT¹'), '_LPT¹');
      expect(sanitizeFileName('console.txt'), 'console.txt');
    });

    test('去除前导/尾随点与空格并回退到默认名称', () {
      expect(sanitizeFileName('  ..报告.pdf.  '), '报告.pdf');
      expect(sanitizeFileName('../notes.pdf'), '_notes.pdf');
      expect(sanitizeFileName(' ...  ', fallback: '课程文件'), '课程文件');
      expect(sanitizeFileName('', fallback: '附件'), '附件');
    });

    test('保留正常中文与空格文件名', () {
      expect(sanitizeFileName('高等数学 第3章 笔记.pdf'), '高等数学 第3章 笔记.pdf');
    });
  });

  group('formatByteSize', () {
    test('统一格式化 B / KB / MB / GB 并在非正值回退 0 B', () {
      expect(formatByteSize(-10), '0 B');
      expect(formatByteSize(0), '0 B');
      expect(formatByteSize(512), '512 B');
      expect(formatByteSize(6144), '6.0 KB');
      expect(formatByteSize(1536 * 1024), '1.5 MB');
      expect(formatByteSize(2 * 1024 * 1024 * 1024), '2.00 GB');
    });
  });
}
