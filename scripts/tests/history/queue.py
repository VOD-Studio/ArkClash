#!/usr/bin/env python3
"""在 Linux 私有目录内回放两个 Go 依赖的权限拒绝，不创建系统 TUN。"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from process_group import capture

HERE = Path(__file__).resolve().parent
GVISOR = 'github.com/metacubex/gvisor'
MIHOMO = 'github.com/metacubex/mihomo'


def archived(rev, path):
    return subprocess.check_output(['git', 'show', f'{rev}:{path}'])


def replay(root, env, fix, test, fixture):
    for rev in (fix + '^', fix):
        work = root / rev
        work.mkdir()
        for name in ('go.mod', 'go.sum'):
            (work / name).write_bytes(archived(rev, 'core/' + name))
        for name in ('queue_linux.go', fixture):
            shutil.copyfile(HERE / name, work / name)

        def go(*args):
            result = capture(['go', *args], cwd=work, env=env, text=True, timeout=120)
            if result.returncode:
                raise SystemExit(f'{rev} go {args[0]} 失败：\n{result.stdout}')
            return result.stdout

        if fix == 'cea9db63' and rev == fix:
            module = json.loads(go('mod', 'download', '-json', GVISOR))
            shutil.copytree(module['Dir'], work / 'gvisor', copy_function=shutil.copyfile)
            subprocess.run(['patch', '-s', '--batch', '-F0', '-p1'], cwd=work / 'gvisor',
                           input=archived(rev, 'scripts/gvisor-fdbased.patch'), check=True)
            go('mod', 'edit', '-replace', GVISOR + '=./gvisor')
        elif fix == '7beaee52':
            # 只编译 DIRECT 及其公共基类、解析器，避免引入其他隧道协议和平台后端。
            module = json.loads(go('mod', 'download', '-json', MIHOMO))
            (work / 'outbound').mkdir()
            for name in ('base.go', 'direct.go', 'util.go'):
                shutil.copyfile(Path(module['Dir']) / 'adapter/outbound' / name, work / 'outbound' / name)
            if rev == fix:
                (work / 'loopback.go').write_bytes(archived(rev, 'core/loopback.go'))

        go('test', '-c', '-mod=readonly', '-vet=off', '-tags=with_gvisor', '-o', 'probe', '.')
        # 新进程隔离 seccomp 和 mihomo 的接口缓存，不能在已枚举成功后复用缓存。
        for mode in ('control', 'fixed' if rev == fix else 'original'):
            result = capture(['./probe', '-test.v', '-test.timeout=5s'], cwd=work, text=True,
                             env=dict(env, QUEUE_MODE=mode), timeout=10)
            if result.returncode or f'--- PASS: {test} (' not in result.stdout:
                raise SystemExit(f'{rev} {mode} 失败：\n{result.stdout}')
            print(rev, mode, result.stdout, sep='\n', end='', flush=True)


if __name__ == '__main__':
    if sys.platform != 'linux':
        raise SystemExit('队列回放需要 Linux、libseccomp 和本地 Go 依赖归档')
    cache = Path(subprocess.check_output(['go', 'env', 'GOMODCACHE'], text=True).strip())
    with tempfile.TemporaryDirectory(prefix='queue-') as temp:
        root = Path(temp)
        # 只把已有模块压缩包当作只读代理；工作目录、解包、构建和补丁均不写入公共缓存。
        env = dict(os.environ, GOPROXY=(cache / 'cache/download').as_uri(), GONOPROXY='none',
                   GOWORK='off', GOFLAGS='-modcacherw', GOTOOLCHAIN='local', GOMAXPROCS='4',
                   GOMODCACHE=str(root / 'modules'), GOCACHE=str(root / 'build'), GOPATH=str(root / 'go'),
                   HOME=temp, TMPDIR=temp, CGO_ENABLED='1', DISABLE_LOOPBACK_DETECTOR='false')
        replay(root, env, 'cea9db63', 'TestQueue', 'queue_fd_test.go')
        replay(root, env, '7beaee52', 'TestDirectUDP', 'queue_udp_test.go')
