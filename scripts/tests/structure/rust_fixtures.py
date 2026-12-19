"""用实际 Clippy 和本地对照仓库验证 Rust 结构检查。"""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO))
from scripts.tests.git_fixture import init_git_fixture
sys.path[:0] = [str(REPO / 'scripts/check/structure'), str(REPO / 'scripts/lib')]

import rust_guard as gate


class RustFixtureTest(unittest.TestCase):
    source = 'src/lib.rs'

    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        init_git_fixture(self.root)
        self.write('Cargo.toml', '''
[package]
name = "structure-fixture"
version = "0.1.0"
edition = "2024"
[workspace]
exclude = ["external"]
[dependencies]
outside = { path = "external" }
''')
        self.write('external/Cargo.toml', '''
[package]
name = "outside"
version = "0.1.0"
edition = "2024"
''')
        self.write(
            'external/src/lib.rs',
            'pub enum Kind { First, Second, Third }\n',
        )
        self.write('rust-toolchain.toml', (REPO / 'rust-toolchain.toml').read_text())
        self.write(self.source, '')
        self.run_command('cargo', 'generate-lockfile', '--offline')

    def run_command(self, *argv):
        subprocess.run(argv, cwd=self.root, check=True, capture_output=True)

    def write(self, relative, contents):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents)

    def commit(self, *paths):
        self.run_command('git', 'add', '--', *paths)
        self.run_command('git', 'commit', '-qm', '比较提交')

    def check(self):
        with patch.object(gate, 'ROOT', self.root):
            gate.main()

    def test_直接构造请求视图仅允许在标准管道内(self):
        path = 'crates/ubaa_core/src/facade/read/sample.rs'
        source = """
fn read(&self) {
    read_with_fallback!(self, route, self.runtime_for(route.mode));
    // self.runtime_for(route.mode);
    let _ = "self.open_call(route, false)";
    self /* 注释 */ . runtime_for (route);
    self.open_call(route, false);
    read_with_fallback!(self, route, self.runtime_for(other.mode));
    read_with_fallback!(self, route, self.open_call(route.mode, false));
}
"""
        result = gate.facade_runtime_bypasses(path, gate.Source(source.encode()))
        self.assertEqual([method for _, method in result], ['runtime_for', 'open_call', 'runtime_for', 'open_call'])
        self.assertEqual(gate.facade_runtime_bypasses(self.source, gate.Source(source.encode())), [])

    def test_新增通配和无理由抑制阻断且存量不变通过(self):
        source = '''
pub enum Kind { First, Second, Third }
pub enum Pair { First, Second }
pub fn own(kind: Kind) -> i32 {
    use Kind as Chosen;
    match kind { Chosen::First => 0, _ => 1 }
}
type Alias = Kind;
pub fn type_alias(kind: Alias) -> i32 {
    match kind { Alias::First => 0, _ => 1 }
}
pub fn two(kind: Pair) -> i32 {
    match kind { Pair::First => 0, _ => 1 }
}
pub fn external(kind: outside::Kind) -> i32 {
    match kind { outside::Kind::First => 0, _ => 1 }
}
pub mod aliased {
    use outside::{Kind as Chosen};
    pub fn external(kind: Chosen) -> i32 {
        match kind { Chosen::First => 0, _ => 1 }
    }
}

pub mod via_glob {
    use outside::*;
    pub fn external(kind: Kind) -> i32 {
        match kind { Kind::First => 0, _ => 1 }
    }
}
pub trait Marker { fn external_self(&self) -> i32; }
impl Marker for outside::Kind {
    fn external_self(&self) -> i32 {
        match self { Self::First => 0, _ => 1 }
    }
}

#[allow(unused_variables)]
pub fn suppressed(value: u32) {}
#[cfg_attr(any(), expect(unused_variables))]
pub fn disabled_cfg(_value: u32) {}
#[expect(unused_variables, reason = "夹具用参数触发 lint")]
pub fn explained(value: u32) {}
// #[allow(unused_variables)]
pub const TEXT: &str = r#"#[allow(unused_variables)]"#;
'''
        self.write(self.source, source)
        with self.assertRaises(ValueError) as failure:
            self.check()
        output = str(failure.exception)
        self.assertRegex(output, r'C1-Rust .*:own:Kind')
        self.assertRegex(output, r'C1-Rust .*:two:Pair')
        self.assertRegex(output, r'C1-Rust .*:type_alias:Kind')
        self.assertNotRegex(output, r'C1-Rust .*:external(?:_self)?:')
        self.assertRegex(output, r'F1 .*:suppressed:.*unused_variables')
        self.assertRegex(output, r'F1 .*:disabled_cfg:.*unused_variables')
        self.assertNotRegex(output, r'F1 .*:explained:')

        self.commit('Cargo.toml', 'Cargo.lock', 'rust-toolchain.toml', self.source, 'external')
        baselines = []
        for rule, values in gate.measure(self.root, [self.source]).items():
            baseline = f'scripts/check/structure/baseline/{rule}.json'
            self.write(baseline, json.dumps(values))
            baselines.append(baseline)
        self.check()
        self.commit(*baselines)

        self.write(self.source, source + '\n#[allow(dead_code)]\nfn appended() {}\n')
        self.run_command('git', 'add', '--', self.source)
        self.write(self.source, source)
        with self.assertRaisesRegex(ValueError, r'F1 index .*:appended:allow:dead_code'):
            self.check()

    def test_generic_default_equals_does_not_truncate_terminator(self):
        parsed = gate.Source(
            b'pub fn generic<T = i32>() { let _x = 1; }\n'
            b'impl<const N: usize = 4> Foo<N> { pub fn m() {} }\n'
        )
        labels = set(parsed.items.values())
        self.assertIn(('fn', 'generic'), labels)
        self.assertIn(('impl', 'Foo'), labels)

    def test_合并检查拒绝普通警告且保留两项专项诊断(self):
        self.write(self.source, 'pub fn unused(value: u32) {}')
        with patch.object(subprocess, 'Popen', wraps=subprocess.Popen) as run:
            with self.assertRaisesRegex(ValueError, 'Clippy'):
                list(gate.clippy(self.root, None, strict=True))
        run.assert_called_once()
        command = run.call_args.args[0]
        self.assertTrue({'--locked', '--keep-going', '--workspace', '--all-targets', '--all-features',
                         '--message-format=json'} <= set(command))
        self.assertIn('--force-warn=clippy::wildcard_enum_match_arm', command)
        self.assertIn('--force-warn=clippy::match_wildcard_for_single_variants', command)
        self.write(self.source, '''
pub enum Kind { First, Second, Third }
pub enum Pair { First, Second }
pub fn many(kind: Kind) -> i32 { match kind { Kind::First => 0, _ => 1 } }
pub fn one(kind: Pair) -> i32 { match kind { Pair::First => 0, _ => 1 } }
''')
        codes = set()
        with self.assertRaisesRegex(ValueError, 'Clippy'):
            for event in gate.clippy(self.root, None, strict=True):
                codes.add(event['message']['code']['code'])
        self.assertEqual(codes, set(gate.CLIPPY_LINTS))


if __name__ == '__main__':
    unittest.main()
