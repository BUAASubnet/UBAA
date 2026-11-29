"""用根 Pub 工作区解析 Dart AST，并按 Git 快照比较结构额度。"""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from urllib.parse import urljoin

sys.dont_write_bytecode = True
CHECK_DIR = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(CHECK_DIR), str(CHECK_DIR.parent / 'lib')]
from dart_sources import SourceClosure, dart_snapshot
from ratchet import compare_snapshots, comparison_ref
from repo import ROOT as REPO
from source_files import classify

ROOT = REPO
CONFIG = REPO / '.dart_tool/package_config.json'
SCRIPT = Path(__file__).with_name('dart_ast.dart')
LIMITS = {'A3': 100, 'B1': 7, 'B2': 15, 'B2-params': 0}
OBSERVED = 'C1-Dart-dispatch'


def package_config(snapshot, packages, temp):
    if not CONFIG.is_file():
        raise ValueError('缺少根工作区包配置，请先执行 just flutter-dependencies')
    config = json.loads(CONFIG.read_text())
    if not any(package['name'] == 'analyzer' for package in config['packages']):
        raise ValueError('根工作区包配置缺少 analyzer，请执行 just flutter-dependencies')
    own = []
    for name, relative in packages.items():
        contents = snapshot[f'{relative}/pubspec.yaml'].decode()
        sdk = re.search(r'^\s+sdk:\s*[^\d\n]*(\d+\.\d+)', contents, re.M)
        item = {'name': name, 'rootUri': (temp / relative).as_uri(), 'packageUri': 'lib/'}
        if sdk:
            item['languageVersion'] = sdk[1]
        own.append(item)
    external = []
    root_uri = REPO.as_uri() + '/'
    for package in config['packages']:
        uri = urljoin(CONFIG.as_uri(), package['rootUri'])
        if uri != REPO.as_uri() and not uri.startswith(root_uri) and package['name'] not in packages:
            external.append({**package, 'rootUri': uri})
    return {'configVersion': config['configVersion'], 'packages': external + own}


def measure(root, snapshot):
    if not snapshot:
        return {rule: {} for rule in (*LIMITS, OBSERVED)}
    packages = {name: lib.parent.relative_to(root).as_posix()
                for name, lib in SourceClosure(root, contents=snapshot).packages.items()}
    owners = {path: name for name, path in packages.items() if name != 'ubaa_test_support'}
    with tempfile.TemporaryDirectory(prefix='ubaa-dart-structure-') as directory:
        temp = Path(directory).resolve()
        owned, targets = [], {}
        for path, contents in snapshot.items():
            if not path.endswith('.dart'):
                continue
            absolute = temp / path
            absolute.parent.mkdir(parents=True, exist_ok=True)
            absolute.write_bytes(contents)
            parts = path.split('/')
            package = owners.get('/'.join(parts[:2]))
            if package is None or len(parts) < 4 or parts[2] not in {'lib', 'bin'}:
                continue
            owned.append(str(absolute))
            if classify(path, lambda: contents) == 'handwritten':
                targets[str(absolute)] = f'{package}:{path}'
        config_path = temp / '.dart_tool/package_config.json'
        config_path.parent.mkdir()
        config_path.write_text(json.dumps(package_config(snapshot, packages, temp)))
        request = temp / 'structure.json'
        request.write_text(json.dumps({'root': str(temp), 'owned': owned, 'targets': targets}))
        result = subprocess.run(
            ['just', 'dart', f'--packages={CONFIG}', str(SCRIPT), str(request)],
            cwd=REPO, stdout=subprocess.PIPE, check=True,
        )
        return json.loads(result.stdout)


def main(reference=None):
    root = ROOT.resolve()
    reference = comparison_ref(root, reference)
    index_contents, worktree_contents = dart_snapshot(root, index=True), dart_snapshot(root)
    worktree = measure(root, worktree_contents)
    index = worktree if index_contents == worktree_contents else measure(root, index_contents)
    prior = None

    def seed(rule):
        nonlocal prior
        if prior is None:
            contents = dart_snapshot(root, reference=reference) if reference else {}
            prior = (worktree if contents == worktree_contents
                     else index if contents == index_contents else measure(root, contents))
        return prior[rule]

    errors = []
    if index[OBSERVED] != worktree[OBSERVED]:
        for key, count in sorted(index[OBSERVED].items()):
            print(f'{OBSERVED} 暂存区 {key}：{count}')
    for key, count in sorted(worktree[OBSERVED].items()):
        print(f'{OBSERVED} 工作区 {key}：{count}')
    for rule, limit in LIMITS.items():
        errors.extend(compare_snapshots(root, rule, reference, index[rule], worktree[rule],
                                       lambda _: limit, lambda key, value: f'{key}：{value}',
                                       lambda: seed(rule)))
    if errors:
        raise ValueError('\n'.join(errors))
    print('Dart A3、B1、B2 检查通过，C1 仅观测')


if __name__ == '__main__':
    try:
        main(os.environ.get('UBAA_STRUCTURE_BASE'))
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error)) from error
