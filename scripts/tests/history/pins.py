"""在独立检出和模块缓存中重放发布输入；只查可取得性与实际版本，不运行旧依赖。"""
from pathlib import Path
import os
import re
import sys
import tempfile

from process_group import capture

ROOT = Path.cwd()
SUBMODULE = 'third_party/mahoro'
REMOTE = 'https://github.com/VOD-Studio/mahoro.git'
NET = 'golang.org/x/net'
TEXT = 'golang.org/x/text'

# 下限取项目当次实际采用的修订，不推断各上游缺陷开始或结束的版本。
NOVEMBER = {
    'github.com/andybalholm/brotli': ('v1.1.1', 'v1.2.7'),
    'github.com/klauspost/compress': ('v1.17.9', 'v1.20.2'),
    'golang.org/x/crypto': ('v0.33.0', 'v0.57.0'),
    'golang.org/x/mod': ('v0.20.0', 'v0.41.0'),
    NET: ('v0.35.0', 'v0.60.0'),
    'golang.org/x/sync': ('v0.11.0', 'v0.23.0'),
    'golang.org/x/sys': ('v0.30.0', 'v0.48.0'),
    'golang.org/x/term': ('v0.29.0', 'v0.46.0'),
    TEXT: ('v0.22.0', 'v0.42.0'),
    'golang.org/x/tools': ('v0.24.0', 'v0.49.0'),
}
DECEMBER = {
    'github.com/gobwas/ws': ('v1.4.0', 'v1.5.0'),
    'golang.org/x/crypto': ('v0.57.0', 'v0.60.0'),
    'golang.org/x/mod': ('v0.41.0', 'v0.42.0'),
    NET: ('v0.60.0', 'v0.64.0'),
    'golang.org/x/sync': ('v0.23.0', 'v0.25.0'),
    'golang.org/x/sys': ('v0.48.0', 'v0.50.0'),
    'golang.org/x/term': ('v0.46.0', 'v0.48.0'),
    TEXT: ('v0.42.0', 'v0.44.0'),
    'golang.org/x/tools': ('v0.49.0', 'v0.52.0'),
}


def run(cwd, env, *command):
    result = capture(command, cwd=cwd, env=env, text=True, timeout=120)
    if result.returncode:
        raise RuntimeError(f'{command} 退出 {result.returncode}: {result.stdout}')
    return result.stdout


def checkout(root, env, rev, pin, fixed):
    work = root / rev
    work.mkdir()

    def git(*args):
        return run(work, env, 'git', *args).strip()

    # 主仓只移入真实的子模块配置和索引项，不借用现有子模块的对象、引用或 URL 配置。
    git('init', '-q')
    (work / '.gitmodules').write_text(run(ROOT, env, 'git', 'show', rev + ':.gitmodules'))
    url = git('config', '--file', '.gitmodules', '--get', f'submodule.{SUBMODULE}.url')
    entry = run(ROOT, env, 'git', 'ls-tree', rev, SUBMODULE).split()
    if url != REMOTE or entry != ['160000', 'commit', pin, SUBMODULE]:
        raise RuntimeError(f'{rev} 非预期的发布输入：{url} {entry}')
    git('add', '.gitmodules')
    git('update-index', '--add', '--cacheinfo', f'160000,{pin},{SUBMODULE}')
    result = capture(['git', 'submodule', 'update', '--init', '--depth=1', '--single-branch', '--', SUBMODULE],
                     cwd=work, env=env, text=True, timeout=60)
    if fixed:
        if result.returncode or git('-C', SUBMODULE, 'rev-parse', 'HEAD') != pin:
            raise RuntimeError(f'{rev} 未能检出 {pin}: {result.stdout}')
        git('-C', SUBMODULE, 'diff', '--exit-code', 'HEAD')
    else:
        # 克隆失败、超时、鉴权失败或通用的直接获取失败均不能当作远端缺对象。
        rejection = f'fatal: remote error: upload-pack: not our ref {pin}'
        if result.returncode != 128 or rejection not in result.stdout.splitlines():
            raise RuntimeError(f'{rev} 未收到指定对象的拒绝：{result.stdout}')
    if git('-C', SUBMODULE, 'remote', 'get-url', 'origin') != REMOTE:
        raise RuntimeError('子模块未使用历史公开地址')
    print('Pins-001', rev, 'green HEAD' if fixed else 'red not our ref', pin, flush=True)


def number(version):
    match = re.fullmatch(r'(?:go|v)(\d+)\.(\d+)\.(\d+)', version)
    if not match:
        raise ValueError(f'此回放只比较正式版本：{version}')
    return tuple(map(int, match.groups()))


def check(key, rev, actual, bounds, fixed):
    expected = {name: pair[fixed] for name, pair in bounds.items()}
    below = {name for name, value in actual.items() if number(value) < number(bounds[name][1])}
    if actual != expected or below != (set() if fixed else set(bounds)):
        raise RuntimeError(f'{key} {rev} 期望 {expected}，实际 {actual}，低于下限 {below}')
    print(key, rev, 'green' if fixed else 'red', *(f'{k}@{v}' for k, v in actual.items()), flush=True)


def modules(go, bounds, target='all'):
    # 查构建列表而非 require 行；replace 后须检查实际来源及版本。
    selected = {}
    for line in go('list', '-mod=readonly', '-m', target).splitlines():
        fields = line.split()
        if fields and fields[0] in bounds:
            path, version = fields[-2:]
            if path != fields[0]:
                raise RuntimeError(f'模块来源改变：{line}')
            selected[path] = version
    return selected


def go_inputs(root, env):
    # 只用本机已安装的两套编译器；模块图另用临时缓存和匿名公共代理解析。
    local = dict(env, GOTOOLCHAIN='local', GOPROXY='off')
    for name in ('HOME', 'GOPATH', 'GOMODCACHE'):
        if name in os.environ:
            local[name] = os.environ[name]
    cache = run(root, local, 'go', 'env', 'GOMODCACHE').strip()
    tools = dict(env, GOMODCACHE=cache, GOPROXY='off')
    mirror = (Path(cache) / 'cache/download').as_uri()
    graph = dict(env, GOTOOLCHAIN='local', GOPROXY=mirror + ',https://proxy.golang.org')
    for key, sha, bounds in [('Pins-002', 'f48a9a80', NOVEMBER), ('Pins-003', '854bc527', None),
                             ('Pins-004', 'd72225a8', DECEMBER)]:
        for fixed in (False, True):
            rev = sha if fixed else sha + '^'
            version = 'go' + run(ROOT, env, 'git', 'show', rev + ':.go-version').strip()
            pinned = dict(tools, GOTOOLCHAIN=version)
            if bounds is None:
                compiler = run(root, pinned, 'go', 'tool', 'compile', '-V=full').strip()
                check(key, rev, {'compile': compiler.removeprefix('compile version ')},
                      {'compile': ('go1.27.4', 'go1.27.5')}, fixed)
                continue
            work = root / rev
            work.mkdir()
            for name in ('go.mod', 'go.sum'):
                (work / name).write_text(run(ROOT, env, 'git', 'show', rev + ':core/' + name))
            goroot = run(work, pinned, 'go', 'env', 'GOROOT').strip()

            def go(*args):
                return run(work, graph, Path(goroot) / 'bin/go', *args)

            check(key, rev, modules(go, bounds), bounds, fixed)
            if sha == 'd72225a8' and fixed:
                boundary(go, work)


def boundary(go, work):
    # 相邻版本的校验和来自 https://sum.golang.org/lookup/golang.org/x/net@v0.63.0 。
    with (work / 'go.sum').open('a') as sums:
        sums.write('golang.org/x/net v0.63.0/go.mod h1:15JLg3IX1bLjHK264EZQEbIpTiR/KVLuo9CTRWd0pig=\n')
    go('mod', 'edit', '-droprequire=' + TEXT, f'-replace={NET}={NET}@v0.63.0')
    bounds = {NET: ('v0.63.0', 'v0.64.0')}
    # 相邻版本的整张依赖图不在历史校验和内；只查询被替换的模块，恢复后再查传递依赖。
    check('Pins-005', 'd72225a8+replace', modules(go, bounds, NET), bounds, False)
    go('mod', 'edit', '-dropreplace=' + NET)
    check('Pins-005', 'd72225a8-replace', modules(go, bounds, NET), bounds, True)
    selected = modules(go, (NET, TEXT))
    if selected != {NET: 'v0.64.0', TEXT: 'v0.44.0'}:
        raise RuntimeError(f'移除直接要求后，传递依赖选择错误：{selected}')
    print('Pins-005 d72225a8 green transitive', TEXT, selected[TEXT], flush=True)


with tempfile.TemporaryDirectory(prefix='pins-') as temp:
    root = Path(temp)
    env = dict(PATH=os.environ['PATH'], HOME=temp, LC_ALL='C', GIT_CONFIG_NOSYSTEM='1',
               GIT_CONFIG_GLOBAL=os.devnull, GIT_TERMINAL_PROMPT='0', GIT_NO_LAZY_FETCH='1',
               GOENV='off', GOAUTH='off', GOWORK='off', GOTELEMETRY='off')
    groups = set(sys.argv[1:] or ('gitlink', 'go'))
    if groups - {'gitlink', 'go'}:
        raise ValueError('CASES 只接受 gitlink 或 go')
    if 'gitlink' in groups:
        checkout(root, env, '8b5fae7b^', '52d624b8d58db8cced6f1ebd024f057f18f88465', False)
        checkout(root, env, '8b5fae7b', '07965e542ba01124017184918f9d9b8db47041e6', True)
    if 'go' in groups:
        go_inputs(root, env)
