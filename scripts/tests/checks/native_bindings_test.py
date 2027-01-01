#!/usr/bin/env python3
"""关闭 Web 后只保留原生 import，生成器结构变化时失败关闭。"""
import importlib.util
from pathlib import Path
import tempfile
import unittest
ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('native_bindings', ROOT / 'scripts/lib/native_bindings.py')
native = importlib.util.module_from_spec(spec)
spec.loader.exec_module(native)


class NativeBindingsTest(unittest.TestCase):
    def test_native_import_and_stale_web_output(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            entry = root / 'frb_generated.dart'
            entry.write_text("import 'frb_generated.io.dart'\n    if (dart.library.js_interop) 'frb_generated.web.dart';\n// 其他内容\n")
            web = root / 'frb_generated.web.dart'
            web.write_text('// 过时的 Web 生成物')
            native.normalize(root)
            self.assertEqual(entry.read_text(), "import 'frb_generated.io.dart';\n// 其他内容\n")
            self.assertFalse(web.exists())

    def test_unknown_generator_shape_is_rejected_without_deletion(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / 'frb_generated.dart').write_text('// 未知结构')
            (root / 'frb_generated.web.dart').touch()
            with self.assertRaises(ValueError):
                native.normalize(root)
            self.assertTrue((root / 'frb_generated.web.dart').exists())

    def test_client_exports_cloud_sync_api(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / 'frb_generated.dart').write_text(
                "import 'frb_generated.io.dart' if (dart.library.js_interop) 'frb_generated.web.dart';\n"
            )
            sync = root / 'api/cloud_sync'
            sync.mkdir(parents=True)
            for name in ('vault', 'models', 'store'):
                (sync / f'{name}.dart').touch()
            client = sync.parent / 'client.dart'
            client.write_text("// 客户端\nimport 'cloud_sync/store.dart';\n\nclass BridgeClient {}\n")
            native.normalize(root)
            self.assertEqual(client.read_text(),
                             "// 客户端\nimport 'cloud_sync/store.dart';\n\n"
                             "export 'cloud_sync/models.dart';\n"
                             "export 'cloud_sync/store.dart';\n"
                             "export 'cloud_sync/vault.dart';\n\nclass BridgeClient {}\n")

    def test_dispose_override_is_normalized_when_present(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / 'frb_generated.dart').write_text(
                "import 'frb_generated.io.dart'\n"
                "    if (dart.library.js_interop) 'frb_generated.web.dart';\n"
            )
            api = root / 'api'
            api.mkdir()
            client = api / 'client.dart'
            client.write_text(
                '  @override\n  Future<void> dispose();\n'
            )
            native.normalize(root)
            self.assertEqual(client.read_text(), '  Future<void> dispose();\n')


if __name__ == '__main__':
    unittest.main()
