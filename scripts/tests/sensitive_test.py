"""敏感扫描必须覆盖待提交 blob，并明确拒绝未能读取的候选。"""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
if __name__ == '__main__':
    sys.path.insert(0, str(ROOT))
from scripts.tests.git_fixture import init_git_fixture
MARKER = "UBAA_TEST_" + "USERNAME=synthetic-check-only"


class SensitiveTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        (self.root / "scripts/check").mkdir(parents=True)
        (self.root / "scripts/lib").mkdir()
        for name in ["scripts/check/sensitive.py", "scripts/lib/repo.py"]:
            shutil.copyfile(ROOT / name, self.root / name)
        init_git_fixture(self.root)

    def git(self, *arguments):
        return subprocess.run(["git", "-C", str(self.root), *arguments],
                              check=True, capture_output=True)

    def scan(self):
        return subprocess.run([sys.executable, str(self.root / "scripts/check/sensitive.py")],
                              capture_output=True, text=True)

    def test_暂存敏感正文不能被工作区清理遮盖(self):
        sample = self.root / "sample.txt"
        sample.write_text(MARKER)
        self.git("add", "sample.txt")
        sample.write_text("已清理的工作区版本")
        result = self.scan()
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn(MARKER, result.stdout + result.stderr)

    def test_未暂存新文件也必须检查且不输出正文(self):
        (self.root / "new.txt").write_text(MARKER)
        result = self.scan()
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn(MARKER, result.stdout + result.stderr)

    def test_断开的符号链接必须失败关闭(self):
        (self.root / "unreadable.txt").symlink_to(self.root / "absent")
        result = self.scan()
        self.assertNotEqual(result.returncode, 0)

    def test_暂存后删除工作区仍检查原blob(self):
        sample = self.root / "deleted.txt"
        sample.write_text(MARKER)
        self.git("add", "deleted.txt")
        sample.unlink()
        self.assertNotEqual(self.scan().returncode, 0)

    def test_安全文件及忽略的本地凭据不被读取(self):
        (self.root / ".gitignore").write_text(".env\n.env.local\n")
        for name in (".env", ".env.local"):
            (self.root / name).write_text(MARKER)
        (self.root / "safe.txt").write_text("普通源码")
        self.assertEqual(self.scan().returncode, 0)

    def test_相邻空凭据键允许但填写后的账号和Token拒绝(self):
        sample = self.root / ".env.example"
        keys = ("UBAA_TEST_USERNAME", "UBAA_TEST_PASSWORD", "CLOUDFLARE_API_TOKEN")
        sample.write_text("\n".join(f"{key}=\n" for key in keys))
        self.git("add", ".env.example")
        self.assertEqual(self.scan().returncode, 0)
        for key in keys:
            with self.subTest(key=key):
                sample.write_text(f'{key} = "synthetic-secret"\n')
                result = self.scan()
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("synthetic-secret", result.stderr)

    def test_会话和通知授权文件按完整文件名或点分后缀拒绝(self):
        folder = self.root / "accounts" / ("a" * 32)
        folder.mkdir(parents=True)
        for name in ("session.json", "session.enc", "notification-grant.enc"):
            for sample in (self.root / name, folder / name, folder / f"backup.{name}"):
                with self.subTest(path=sample):
                    sample.touch()
                    result = self.scan()
                    sample.unlink()
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("禁止提交的敏感路径", result.stderr)
        (folder / "mysession.enc").touch()
        (folder / "notification-grant.enc.md").touch()
        self.assertEqual(self.scan().returncode, 0)

    def test_根配置即使没有凭据也不得暂存(self):
        (self.root / ".env").write_text("UBAA_DISTRIBUTION_CHANNEL=test\n")
        self.git("add", ".env")
        self.assertIn("禁止提交的敏感路径", self.scan().stderr)

    def test_家目录路径在工作区与暂存区均拒绝且不输出正文(self):
        for prefix in ("/" + "Users/", "/" + "home/", "C:" + "\\Users\\"):
            for user in ("alice", "bob", "synthetic-person", "private", "<user>suffix"):
                marker = prefix + user + ("\\" if "\\" in prefix else "/") + "report.txt"
                with self.subTest(prefix=prefix, user=user):
                    sample = self.root / "personal.txt"
                    sample.write_text(marker)
                    result = self.scan()
                    self.assertNotEqual(result.returncode, 0)
                    self.assertNotIn(marker, result.stdout + result.stderr)
                    self.git("add", "personal.txt")
                    sample.write_text("工作区已清理")
                    self.assertNotEqual(self.scan().returncode, 0)
                    self.git("rm", "-f", "--cached", "personal.txt")
                    sample.unlink()

    def test_逻辑占位和业务home路径允许(self):
        (self.root / "safe.txt").write_text(
            "<private-evidence>/run/log.txt\n<repo-root>/apps\n"
            "/Users/<username>/log.txt\n/home/<user>/log.txt\n/home/<private-evidence>/log.txt\n"
            "https://example.invalid/api/home/student/data\n../features/home/reader.dart\n")
        self.assertEqual(self.scan().returncode, 0)

    def test_Git读取失败明确退出且不打印工具正文(self):
        fake_bin = self.root / "fake-bin"
        fake_bin.mkdir()
        fake_git = fake_bin / "git"
        fake_git.write_text("#!/bin/sh\nprintf '不应转发的底层错误正文' >&2\nexit 2\n")
        fake_git.chmod(0o755)
        environment = dict(os.environ, PATH=str(fake_bin) + os.pathsep + os.environ['PATH'])
        result = subprocess.run([sys.executable, str(self.root / "scripts/check/sensitive.py")],
                                capture_output=True, text=True, env=environment)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Git 读取失败", result.stderr)
        self.assertNotIn("不应转发的底层错误正文", result.stderr)


if __name__ == "__main__":
    unittest.main()
