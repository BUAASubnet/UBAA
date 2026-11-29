"""模块门禁关注真实 library 和依赖，不能仅通过拆文件绕过规模限制。"""

import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

from scripts.tests.git_fixture import init_git_fixture

SCRIPT = Path(__file__).resolve().parents[1] / "check" / "module_graph.py"
spec = importlib.util.spec_from_file_location("module_graph", SCRIPT)
module_graph = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module_graph)


class ModuleGraphTest(unittest.TestCase):
    def scan_workspace(self, files, *, staged=None, reference=None):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()

            def git(*args):
                subprocess.run(['git', '-C', directory, *args], check=True)

            def write(snapshot):
                for name, source in snapshot.items():
                    path = root / name
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_text(source)

            init_git_fixture(root)
            if reference is not None:
                write(reference)
                git('add', '--', *reference)
                git('commit', '-qm', '比较提交')
            if staged is not None:
                write(staged)
                git('add', '--', *staged)
            write(files)
            with patch.object(module_graph, 'ROOT', root), patch('dart_sources.REPOSITORY', root):
                module_graph.main()

    def test_A2_拒绝首次额度掩盖新增超限(self):
        manifest = {'packages/ubaa_host/pubspec.yaml': 'name: ubaa_host\n'}
        path = 'packages/ubaa_host/lib/host.dart'
        baseline = 'scripts/check/structure/baseline/A2.json'
        self.scan_workspace({baseline: json.dumps({path: 1001})},
                            reference={**manifest, path: '// 行\n' * 1001})
        with self.assertRaisesRegex(ValueError, 'A2.*额度 1001 > 1000'):
            self.scan_workspace({path: '// 行\n' * 1001, baseline: json.dumps({path: 1001})},
                                reference=manifest)

    def test_D1_拒绝首次额度掩盖新增逆向导入(self):
        manifests = {'packages/ubaa_ui/pubspec.yaml': 'name: ubaa_ui\n',
                     'packages/ubaa_platform/pubspec.yaml': 'name: ubaa_platform\n',
                     'packages/ubaa_platform/lib/b.dart': 'class B {}\n'}
        path = 'packages/ubaa_ui/lib/a.dart'
        baseline = 'scripts/check/structure/baseline/D1.json'
        allowance = {baseline: json.dumps({f'{path} -> package:ubaa_platform/b.dart': 1})}
        illegal = {path: "import 'package:ubaa_platform/b.dart';\n"}
        self.scan_workspace(allowance, reference={**manifests, **illegal})
        with self.assertRaisesRegex(ValueError, 'D1.*额度 1 > 0'):
            self.scan_workspace({**allowance, **illegal}, reference=manifests)

    def test_A2_仅暂存版本超限(self):
        path = 'packages/ubaa_host/lib/host.dart'
        with self.assertRaisesRegex(ValueError, 'A2 index.*1001.*1000'):
            self.scan_workspace({path: '// 行\n' * 1000}, staged={
                'packages/ubaa_host/pubspec.yaml': 'name: ubaa_host\n',
                path: '// 行\n' * 1001,
            })

    def test_D1_仅暂存版本的清单或源码违规(self):
        manifest = 'packages/ubaa_ui/pubspec.yaml'
        path = 'packages/ubaa_ui/lib/a.dart'
        clean = {manifest: 'name: ubaa_ui\n', path: ''}
        for changed in ({manifest: 'name: ubaa_ui\ndependencies: {ubaa_platform: any}\n'},
                        {path: "import 'package:ubaa_platform/b.dart';\n"}):
            with self.subTest(changed=changed), self.assertRaisesRegex(ValueError, 'D1 index'):
                self.scan_workspace(clean, staged={
                    **clean, **changed,
                    'packages/ubaa_platform/pubspec.yaml': 'name: ubaa_platform\n',
                    'packages/ubaa_platform/lib/b.dart': 'class B {}\n',
                })

    def test_宿主未被导入的library也受聚合上限约束(self):
        self.assertRaisesRegex(ValueError, 'A2.*ubaa_app_host.dart.*1001.*1000', self.scan_workspace, {
            'packages/ubaa_host/pubspec.yaml': 'name: ubaa_host\n',
            'packages/ubaa_host/lib/ubaa_app_host.dart': "part 'callbacks.dart';\n" + '// 行\n' * 499,
            'packages/ubaa_host/lib/callbacks.dart': "part of 'ubaa_app_host.dart';\n" + '// 行\n' * 500,
        })

    def test_生产库禁止逆向导入其他层(self):
        self.assertRaisesRegex(ValueError, 'D1.*ubaa_ui.*ubaa_platform', self.scan_workspace, {
            'packages/ubaa_ui/pubspec.yaml': 'name: ubaa_ui\n',
            'packages/ubaa_ui/lib/a.dart': "import 'package:ubaa_platform/b.dart';\n",
            'packages/ubaa_platform/pubspec.yaml': 'name: ubaa_platform\n',
            'packages/ubaa_platform/lib/b.dart': 'class B {}\n',
        })

    def test_仅声明的逆向生产依赖也会失败(self):
        self.assertRaisesRegex(ValueError, 'D1.*ubaa_domain/pubspec.yaml.*ubaa_ui', self.scan_workspace, {
            'packages/ubaa_domain/pubspec.yaml': 'name: ubaa_domain\ndependencies: {ubaa_ui: any}\n',
            'packages/ubaa_ui/pubspec.yaml': 'name: ubaa_ui\n',
        })

    def test_D3_拒绝生产范围以外的自有依赖环(self):
        path = 'packages/ubaa_host/test/support/'
        files = {
            'packages/ubaa_host/pubspec.yaml': 'name: ubaa_host\n',
            path + 'first.dart': "import 'second.dart';\n",
            path + 'second.dart': 'class Shared {}\n',
        }
        self.scan_workspace(files)
        cycle = {path + 'second.dart': "export 'first.dart';\n"}
        with self.assertRaisesRegex(ValueError, 'D3.*循环.*first.dart.*second.dart'):
            self.scan_workspace({**files, **cycle})
        with self.assertRaisesRegex(ValueError, 'D3.*循环.*first.dart.*second.dart'):
            self.scan_workspace(files, reference=files, staged=cycle)

    def scan(self, files, limit=100):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, source in files.items():
                p = root / name
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text(source)
            return module_graph.inspect(root, limit)

    def test_拆成part仍计入同一个library(self):
        self.assertRaisesRegex(ValueError, "规模", self.scan, {
            "entry.dart": "part 'first.dart';\npart 'second.dart';\n",
            "first.dart": "part of 'entry.dart';\nclass First {}\n",
            "second.dart": "part of 'entry.dart';\nclass Second {}\n",
        }, 5)

    def test_拒绝循环依赖(self):
        self.assertRaisesRegex(ValueError, "循环", self.scan, {
            "first.dart": "import 'second.dart';\n",
            "second.dart": "import 'first.dart';\n",
        })

    def test_条件导入不能隐藏循环(self):
        self.assertRaisesRegex(ValueError, "循环", self.scan, {
            "first.dart": "import 'stub.dart' if (dart.library.io) 'second.dart';\n",
            "stub.dart": "class Stub {}\n",
            "second.dart": "import 'first.dart';\n",
        })

    def test_条件导出和具名包导入参与同一个图(self):
        with tempfile.TemporaryDirectory() as directory:
            package = Path(directory)
            (package / "first.dart").write_text(
                "export 'stub.dart' if (dart.library.io == 'true') 'second.dart' show Thing;")
            (package / "stub.dart").write_text("class Thing {}")
            (package / "second.dart").write_text("import 'package:sample/first.dart';")
            self.assertRaisesRegex(ValueError, "循环", module_graph.inspect,
                                   package, 100, "sample", package)

    def test_不支持的指令不能静默忽略(self):
        self.assertRaisesRegex(ValueError, "不支持", self.scan, {
            "entry.dart": "augment import 'target.dart';\n",
            "target.dart": "class Target {}",
        })

    def test_脚本首行不能隐藏依赖(self):
        self.assertRaisesRegex(ValueError, "循环", self.scan, {
            "entry.dart": "#!/usr/bin/env dart\nimport 'other.dart';\n",
            "other.dart": "import 'entry.dart';\n",
        })

    def test_URI查询片段反斜线明确拒绝(self):
        for suffix in ('?value', '#fragment', '\\other'):
            with self.subTest(suffix=suffix):
                self.assertRaisesRegex(ValueError, "URI|指令", self.scan, {
                    "entry.dart": f"import r'other.dart{suffix}';\n",
                    "other.dart": "class Other {}\n",
                })

    def test_跨扫描域仍拒绝循环(self):
        with tempfile.TemporaryDirectory() as directory:
            package = Path(directory)
            (package / "bridge").mkdir()
            (package / "controller").mkdir()
            (package / "bridge/a.dart").write_text("import '../controller/b.dart';\n")
            (package / "controller/b.dart").write_text("import '../bridge/a.dart';\n")
            self.assertRaisesRegex(ValueError, "循环", module_graph.inspect,
                                   package / "bridge", 100, "sample", package)

    def test_注释换行和同行指令仍参与图(self):
        self.assertRaisesRegex(ValueError, "循环", self.scan, {
            "first.dart": "/* 前导 */ import /* 说明 */ 'second.dart';\n",
            "second.dart": "export 'stub.dart'; import 'first.dart';\n",
            "stub.dart": "class Stub {}\n",
        })

    def test_失效本地导入必须失败(self):
        self.assertRaisesRegex(ValueError, "不存在", self.scan, {
            "entry.dart": "import 'missing.dart';\n",
        })

    def test_拒绝未注册的part(self):
        self.assertRaisesRegex(ValueError, "归属", self.scan, {
            "entry.dart": "class Entry {}\n",
            "part.dart": "part of 'entry.dart';\nclass Hidden {}\n",
        })

    def test_拒绝跨library借用part(self):
        self.assertRaisesRegex(ValueError, "归属", self.scan, {
            "entry.dart": "part 'part.dart';\n",
            "other.dart": "part 'part.dart';\n",
            "part.dart": "part of 'entry.dart';\n",
        })

    def test_允许无环的明确依赖(self):
        result = self.scan({
            "entry.dart": "import 'feature.dart';\n",
            "feature.dart": "import 'shared.dart';\n",
            "shared.dart": "class Shared {}\n",
        })
        self.assertEqual(result["libraries"], 3)


if __name__ == "__main__":
    unittest.main()
