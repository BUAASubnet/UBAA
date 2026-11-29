"""验证合成提交不调用开发者配置的签名器。"""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts.tests.git_fixture import init_git_fixture


class GitFixtureTest(unittest.TestCase):
    def test_全局要求签名时仍能创建合成提交(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            global_config = root / 'gitconfig'
            global_config.write_text('[commit]\n  gpgSign = true\n[gpg]\n  program = /不存在的合成签名器\n')
            repository = root / 'fixture'
            repository.mkdir()
            with patch.dict(os.environ, {'GIT_CONFIG_GLOBAL': str(global_config)}):
                init_git_fixture(repository)
                commit = subprocess.run(
                    ['git', '-C', str(repository), 'commit', '--allow-empty', '-qm', '合成提交'],
                    capture_output=True, text=True,
                )
            self.assertEqual(commit.returncode, 0, commit.stderr)
