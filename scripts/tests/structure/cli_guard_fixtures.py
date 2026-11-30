"""用最小 Dart 入口验证纯 Dart 编译守卫的成功和失败出口。"""
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'scripts/check/structure'))
import cli_guard


class CliGuardTest(unittest.TestCase):
    def check(self, library):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        entry = root / 'entry.dart'
        entry.write_text("import 'dependency.dart';\nvoid main() => use();\n")
        (root / 'dependency.dart').write_text(library)
        return cli_guard.compile_kernel(entry, capture_output=True)

    def test_传递导入_Flutter_时失败(self):
        result = self.check("import 'package:flutter/foundation.dart';\n"
                            "void use() => debugPrint('合成测试');\n")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Dart library 'dart:ui' is not available", result.stderr)
        self.assertIn('package:flutter/foundation.dart', result.stderr)

    def test_纯_Dart_入口通过(self):
        result = self.check("import 'dart:convert';\n"
                            "void use() => jsonEncode('合成测试');\n")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == '__main__':
    unittest.main()
