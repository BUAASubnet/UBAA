"""为脚本测试初始化临时 Git 仓库。"""
import subprocess


def init_git_fixture(root):
    git = ['git', '-C', str(root)]
    subprocess.run([*git, 'init', '-q'], check=True)
    for key, value in (
        ('commit.gpgSign', 'false'),
        ('user.name', '合成测试'),
        ('user.email', 'fixture@example.invalid'),
    ):
        subprocess.run([*git, 'config', '--local', key, value], check=True)
