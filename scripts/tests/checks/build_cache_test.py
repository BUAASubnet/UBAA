#!/usr/bin/env python3
"""验证构建缓存的增长控制与分范围清理入口，不编译 Rust 或 Flutter。"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import tomllib
import unittest

ROOT = Path(__file__).resolve().parents[3]
if __name__ == '__main__':
    sys.path.insert(0, str(ROOT))
from scripts.tests.git_fixture import init_git_fixture
CACHE = ROOT / 'scripts/build/cache.py'
# 多 feature 组合和一次性重建门禁关闭增量编译；日常入口复用本地缓存。
INCREMENTAL_DISABLED = {'core-test-contract', 'check-risk', 'check-strict',
                        'flutter-codegen-check', 'integration-test', 'ohos-check'}
INCREMENTAL_ENABLED = {'test', 'check', 'check-changed', 'flutter-check'}


class GateCacheTest(unittest.TestCase):
    def test_门禁入口关闭增量编译(self):
        dump = json.loads(subprocess.check_output(
            ['just', '--justfile', str(ROOT / 'justfile'), '--dump', '--dump-format', 'json'], text=True))
        for name in sorted(INCREMENTAL_DISABLED | INCREMENTAL_ENABLED):
            with self.subTest(recipe=name):
                attributes = dump['recipes'][name]['attributes']
                expected = name in INCREMENTAL_DISABLED
                self.assertEqual({'env': ['CARGO_INCREMENTAL', '0']} in attributes, expected)

    def test_开发构建只保留行号调试信息(self):
        profile = tomllib.loads((ROOT / 'Cargo.toml').read_text()).get('profile', {})
        self.assertEqual(profile.get('dev', {}).get('debug'), 'line-tables-only')


class CacheCommandTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name) / 'repo'
        self.root.mkdir()
        init_git_fixture(self.root)
        self.write('.gitignore', '/target/\n/apps/ubaa_flutter/build/\n/packages/*/ohos/.cxx\n')

    def write(self, name, data='x' * 4096):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(data)
        return path

    def run_cache(self, *args):
        return subprocess.run(['python3', str(CACHE), '--root', str(self.root), *args],
                              text=True, capture_output=True)

    def test_默认只显示占用(self):
        self.write('target/debug/incremental/a/s-1/dep-graph.bin')
        self.write('packages/ubaa_bindings/ohos/.cxx/default/lib.so')
        result = self.run_cache()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('rust-incremental', result.stdout)
        self.assertIn('ohos', result.stdout)
        self.assertTrue((self.root / 'target/debug/incremental').exists())
        self.assertTrue((self.root / 'packages/ubaa_bindings/ohos/.cxx').exists())

    def test_只清理指定范围(self):
        lock = self.write('target/debug/.cargo-lock', '')
        unit = self.write('target/debug/build/ubaa_core/abcd/libubaa_core.rlib')
        new_cache = self.write('target/debug/incremental/a/s-1/dep-graph.bin').parents[2]
        cargokit = 'apps/ubaa_flutter/build/macos/Pods.build/aarch64-apple-darwin/debug'
        self.write(cargokit + '/.fingerprint/a/hash')
        old_cache = self.write(cargokit + '/incremental/a/s-1/dep-graph.bin').parents[2]
        gradle = self.write('apps/ubaa_flutter/build/app/intermediates/incremental/merge/state.xml', 'gradle')

        with self.subTest(action='show'):
            result = self.run_cache('show')
            self.assertEqual(result.returncode, 0, result.stderr)
            blocks = sum(path.stat().st_blocks for cache in (new_cache, old_cache) for path in cache.rglob('*'))
            summary = next(line for line in result.stdout.splitlines() if line.startswith('rust-incremental'))
            self.assertEqual(summary.split()[1:3], [f'{blocks / 2:.1f}', 'KiB'])

        with self.subTest(action='clean'):
            result = self.run_cache('clean', 'rust-incremental')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(new_cache.exists())
            self.assertFalse(old_cache.exists())
            self.assertTrue(lock.is_file())
            self.assertTrue(unit.is_file())
            self.assertEqual(gradle.read_text(), 'gradle')

    def test_受跟踪文件所在目录拒绝删除且不做任何清理(self):
        self.write('.gitignore', '/apps/ubaa_flutter/build/\n')
        self.write('target/debug/keep.rs', 'tracked')
        subprocess.run(['git', '-C', str(self.root), 'add', '-f', 'target/debug/keep.rs'], check=True)
        self.write('apps/ubaa_flutter/build/macos/lib.a')
        result = self.run_cache('clean', 'flutter-macos', 'rust')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('target', result.stderr)
        self.assertTrue((self.root / 'target/debug/keep.rs').exists())
        self.assertTrue((self.root / 'apps/ubaa_flutter/build/macos/lib.a').exists())

    def test_符号链接不跟随也不删除目标(self):
        outside = Path(self.directory.name) / 'outside'
        outside.mkdir()
        (outside / 'precious').write_text('keep')
        (self.root / 'apps/ubaa_flutter/build').mkdir(parents=True)
        os.symlink(outside, self.root / 'apps/ubaa_flutter/build/macos')
        result = self.run_cache('clean', 'flutter-macos')
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue((outside / 'precious').exists())

    def test_未知范围和空范围失败(self):
        self.assertNotEqual(self.run_cache('clean', 'everything').returncode, 0)
        self.assertNotEqual(self.run_cache('clean').returncode, 0)


if __name__ == '__main__':
    unittest.main()
