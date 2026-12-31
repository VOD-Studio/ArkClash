"""只替换临时 entry，复用项目 Makefile 和预先准备好的 x86_64 库。"""
from pathlib import Path
import os
import re
import shutil
import subprocess
from process_group import capture


def extract(rev, work):
    module = work / 'entry'
    shutil.copytree('entry', module, ignore=shutil.ignore_patterns('build', '.cxx', '.test'), symlinks=True)
    src = module / 'src/main'
    shutil.rmtree(src / 'ets')
    for folder in (src / 'resources').iterdir():
        if folder.is_dir() and folder.name != 'rawfile':
            shutil.rmtree(folder)
    data = subprocess.check_output(['git', 'archive', rev, 'entry/src/main/ets', 'entry/src/main/module.json5',
                                    'entry/src/main/resources', ':(exclude)entry/src/main/resources/rawfile'])
    subprocess.run(['tar', 'xf', '-'], cwd=work, input=data, check=True)
    return src / 'ets'


def build(work, name):
    root = Path.cwd()
    out = root / 'dist/history-runs'
    out.mkdir(parents=True, exist_ok=True)
    cmd = ['bwrap', '--bind', '/', '/', '--dev-bind', '/dev', '/dev', '--die-with-parent']
    for folder in ('entry', '.hvigor', 'dist'):
        (work / folder).mkdir(exist_ok=True)
        cmd += ['--bind', str(work / folder), str(root / folder)]
    result = capture(cmd + ['--', 'make', 'hap', 'ABI=x86_64', 'SKIP_PREP=1'],
                     env=dict(os.environ, MAKEFLAGS=''), text=True, timeout=220)
    (out / (name + '.log')).write_text(result.stdout)
    return result.returncode, re.sub(r'\x1b\[[0-9;]+m', '', result.stdout)
