#!/usr/bin/env python3
"""在临时 Git 仓库中验证生成门禁的写入范围和漂移检测。"""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
if __name__ == '__main__':
    sys.path.insert(0, str(ROOT))
from scripts.tests.git_fixture import init_git_fixture


class CodegenGateTest(unittest.TestCase):
    def run_gate(self, mode, *, check=True):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            shutil.copytree(ROOT / 'scripts', root / 'scripts', ignore=shutil.ignore_patterns('__pycache__'))
            binding = root / 'packages/ubaa_bindings'
            generated = binding / 'lib/src/rust'
            generated.mkdir(parents=True)
            if mode == 'orphan':
                (generated / 'orphan.dart').write_text('已删除的 API')
            (generated / 'existing.dart').write_text('原始生成物\n')
            (generated / 'frb_generated.dart').write_text("import 'frb_generated.io.dart';\n")
            rust = root / 'crates/ubaa_flutter_bridge/src'
            rust.mkdir(parents=True)
            (rust / 'frb_generated.rs').write_text('// 原始生成物\n')
            handwritten = root / 'handwritten.rs'
            handwritten.write_text('未格式化的手写内容')
            sdk = root / 'sdk/bin'
            sdk.mkdir(parents=True)
            (sdk / 'flutter').touch()
            (sdk / 'flutter').chmod(0o755)
            # 工具链版本另有完整合同，此处只隔离生成门禁自身。
            check_script = root / 'scripts/check/flutter-toolchains.sh'
            check_script.write_text('#!/usr/bin/env bash\nexit 0\n')
            check_script.chmod(0o755)
            codegen = root / 'generator'
            codegen.write_text('''#!/usr/bin/env python3
import os
from pathlib import Path
import sys
if '--version' in sys.argv:
    print('flutter_rust_bridge_codegen 2.13.0')
else:
    Path('lib/src/rust').mkdir(parents=True, exist_ok=True)
    Path('lib/src/rust/existing.dart').write_text('原始生成物' + chr(10))
    Path('lib/src/rust/frb_generated.dart').write_text("import 'frb_generated.io.dart' if (dart.library.js_interop) 'frb_generated.web.dart';" + chr(10))
if '--version' in sys.argv:
    pass
elif os.environ['CASE'] == 'untracked':
    Path('lib/src/rust/new.dart').write_text('新增生成物')
elif os.environ['CASE'] == 'tracked':
    Path('lib/src/rust/existing.dart').write_text('漂移')
elif os.environ['CASE'] == 'failure':
    raise SystemExit(7)
''')
            codegen.chmod(0o755)
            fakebin = root / 'bin'
            fakebin.mkdir()
            (fakebin / 'cargo').write_text('#!/bin/sh\nprintf 被改写 > "$TEST_ROOT/handwritten.rs"\n')
            (fakebin / 'cargo').chmod(0o755)
            (fakebin / 'rustfmt').write_text('#!/bin/sh\nexit 0\n')
            (fakebin / 'rustfmt').chmod(0o755)
            def git(*args):
                subprocess.run(['git', '-C', str(root), *args], check=True, capture_output=True)
            init_git_fixture(root)
            git('add', 'packages', 'crates', 'handwritten.rs')
            git('commit', '-qm', '初始')
            if mode == 'staged':
                (generated / 'existing.dart').write_text('暂存漂移')
                git('add', 'packages')
            env = {**os.environ, 'PATH': str(fakebin) + os.pathsep + os.environ['PATH'],
                   'UBAA_FLUTTER_HOME': str(sdk.parent), 'UBAA_FRB_CODEGEN': str(codegen),
                   'CASE': mode, 'TEST_ROOT': str(root)}
            cmd = ['bash', 'scripts/check/flutter-codegen.sh']
            if check:
                cmd.append('--check')
            result = subprocess.run(cmd, cwd=root, env=env, capture_output=True, text=True)
            self.assertEqual(handwritten.read_text(), '未格式化的手写内容')
            if mode == 'orphan':
                self.assertFalse((generated / 'orphan.dart').exists())
            return result

    def test_生成清除孤立绑定且检查报告删除(self):
        self.assertEqual(self.run_gate('orphan', check=False).returncode, 0)
        result = self.run_gate('orphan')
        self.assertEqual(result.returncode, 1)
        self.assertIn('orphan.dart', result.stderr)

    def test_generate_updates_bindings_and_succeeds(self):
        for mode in ['clean', 'tracked', 'untracked']:
            with self.subTest(mode=mode):
                result = self.run_gate(mode, check=False)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotEqual(self.run_gate('failure', check=False).returncode, 0)

    def test_clean_check_passes(self):
        result = self.run_gate('clean', check=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_all_drift_and_generator_failure_fail(self):
        for mode in ['untracked', 'tracked', 'staged', 'failure']:
            with self.subTest(mode=mode):
                self.assertNotEqual(self.run_gate(mode, check=True).returncode, 0)


if __name__ == '__main__':
    unittest.main()
