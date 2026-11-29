"""统一识别手写、生成与第三方源码。"""
from pathlib import Path
import subprocess
import tempfile
import unittest

from scripts.tests.git_fixture import init_git_fixture

from scripts.lib.source_files import GENERATED_HEADERS, classify, handwritten_paths


class SourceFilesTest(unittest.TestCase):
    def test_source_classification(self):
        generated = b'\n'.join(GENERATED_HEADERS)
        cases = [
            ('tools/core_live/src/main.rs', b'', 'handwritten'),
            ('scripts/tests/checks/ci_workflows_test.mjs', b'', 'handwritten'),
            ('crates/ubaa_flutter_bridge/src/frb_generated.rs', generated, 'generated'),
            ('packages/ubaa_bindings/lib/src/rust/frb_generated.dart', generated, 'generated'),
            ('packages/ubaa_bindings/lib/src/rust/manual.dart', b'', 'handwritten'),
            ('packages/ubaa_bindings/cargokit/build_tool/lib/main.dart', b'', 'third_party'),
            ('apps/ubaa_flutter/macos/Flutter/GeneratedPluginRegistrant.swift',
             b'// Generated file. Do not edit.', 'generated'),
            ('apps/ubaa_flutter/macos/Flutter/Manual.swift',
             b'// Generated file. Do not edit.', 'handwritten'),
            ('packages/ubaa_domain/lib/src/privacy/bundled_policy.dart',
             '// 由 docs/site/tech/privacy-policy.md 生成。'.encode(), 'generated'),
            ('packages/ubaa_domain/lib/src/privacy/policy.dart',
             '// 由 docs/site/tech/privacy-policy.md 生成。'.encode(), 'handwritten'),
            ('scripts/README.md', b'', None),
        ]
        for path, content, expected in cases:
            with self.subTest(path=path):
                self.assertEqual(classify(path, lambda: content), expected)

    def test_list_contains_tracked_and_new_tools_but_omits_ignored_sources(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            init_git_fixture(root)
            (root / '.gitignore').write_text('scratch/\n')
            paths = ['scripts/check.mjs', 'tools/main.rs', 'scratch/manual.rs']
            for path in paths:
                absolute = root / path
                absolute.parent.mkdir(exist_ok=True)
                absolute.touch()
            subprocess.run(['git', '-C', directory, 'add', '--', paths[0]], check=True)
            self.assertEqual(list(handwritten_paths(root)), paths[:2])
