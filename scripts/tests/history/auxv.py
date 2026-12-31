"""Engine-018：用历史 OHOS 直接依赖选择在 Linux 子进程中重放 auxv 双重限制。"""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import tomllib

from process_group import capture

HERE = Path(__file__).resolve().parent
FIX = '43a52d6c'
REVISIONS = (FIX + '^', FIX)


def historical(rev, path):
    return subprocess.check_output(['git', 'show', f'{rev}:core/rust/{path}'], text=True)


def run(command, cwd, expected=0):
    result = capture(command, cwd=cwd, text=True, timeout=60)
    if result.returncode != expected:
        raise RuntimeError(f'{command}: 预期 {expected}，得到 {result.returncode}\n{result.stdout}')
    return result.stdout.strip()


def selection(work, rev, package, lock):
    # 只投影该包直接声明的 rustix，避免 ark-api 与 ark-config 互相补齐缺失的特性。
    # 保留目标谓词，由 Cargo 解析 OHOS，而不是在宿主上强设 target_env。
    manifest = tomllib.loads(historical(rev, package + '/Cargo.toml'))
    directory = work / rev / package
    directory.mkdir(parents=True)
    lines = ['[package]', 'name = "selection"', 'version = "0.0.0"', 'edition = "2024"',
             '[[bin]]', 'name = "selection"', 'path = "../../src/main.rs"']
    for selector, table in [('', manifest), *manifest.get('target', {}).items()]:
        dep = table.get('dependencies', {}).get('rustix')
        if dep:
            prefix = f'target.{json.dumps(selector)}.' if selector else ''
            lines.append(f'[{prefix}dependencies.rustix]')
            lines.extend(f'{key} = {json.dumps(value)}' for key, value in dep.items())
    (directory / 'Cargo.toml').write_text('\n'.join(lines))
    (directory / 'Cargo.lock').write_text(lock)
    return run(['cargo', 'tree', '--offline', '--quiet', '--target', 'aarch64-unknown-linux-ohos',
                '--edges', 'normal', '--invert', 'rustix', '--depth', '0', '--format', '{f}'], directory)


def mappings():
    # 取 spawn_blocking 后第一层 JoinError 映射；配置解析自身的错误是内层 Result。
    entries = []
    for rev in REVISIONS:
        for module, function in [('compose', 'build_document'), ('compose', 'load'), ('document', 'raw_profile')]:
            source = historical(rev, f'ark-config/src/{module}.rs')
            body = source.split(f'async fn {function}(', 1)[1].split('\n}', 1)[0]
            mapping = body.split('tokio::task::spawn_blocking(', 1)[1].split('.await', 1)[1].split('?', 1)[0]
            entries.append(f'result.as_ref(){mapping}.unwrap_err(),')
    return '''fn mappings(result: &Result<(), tokio::task::JoinError>, cancel: &CancellationToken)
              -> [&'static str; 6] { [\n''' + '\n'.join(entries) + '\n] }\n'


def probe(work, features):
    # 两版都只额外启用 param，才能从独立消费者调用页大小与时钟接口。
    selected = json.dumps(sorted(set(features.split(',')) | {'param'}))
    (work / 'Cargo.toml').write_text(f'''[package]
name = "auxv-probe"
version = "0.0.0"
edition = "2024"
[dependencies]
rustix = {{ version = "1", default-features = false, features = {selected} }}
tokio = {{ version = "1", features = ["rt"] }}
tokio-util = {{ version = "0.7", features = ["rt"] }}
''')
    run(['cargo', 'rustc', '--offline', '--quiet', '--', '-C', 'link-arg=' + str(work / 'restrict.o'),
         '-C', 'link-arg=-lseccomp'], work)
    return work / 'target/debug/auxv-probe'


def check_panic(output):
    if not re.search(r'panicked at .*rustix-1\.1\.6/src/backend/linux_raw/param/auxv\.rs:269:\d+:\n'
                     r'called `Result::unwrap\(\)` on an `Err` value: \(\)', output):
        raise RuntimeError('未出现历史 rustix auxv 初始化 panic：\n' + output)


def check_translations(binary, work):
    output = run([binary, 'translation'], work)
    check_panic(output)
    old = 'invalid_yaml profile_settings_io invalid_yaml'
    for kind, fixed in [('panic', 'core_panic core_panic core_panic'),
                        ('panic+cancel', 'core_panic core_panic core_panic'),
                        ('cancel', 'script_canceled profile_settings_io script_canceled')]:
        if f'{kind} {old} {fixed}' not in output.splitlines():
            raise RuntimeError('JoinError 翻译不符：\n' + output)
        print('Engine-018', kind, old, '→', fixed)


def main(work):
    os.environ.update(CARGO_TARGET_DIR=str(work / 'target'), CARGO_PROFILE_DEV_DEBUG='0',
                      CARGO_TERM_COLOR='never', RUST_BACKTRACE='0')
    run(['cc', '-c', HERE / 'auxv_restrict.c', '-o', 'restrict.o'], work)
    (work / 'src').mkdir()
    shutil.copyfile(HERE / 'auxv_probe.rs', work / 'src/main.rs')
    (work / 'src/mappings.rs').write_text(mappings())
    expected = f"{os.sysconf('SC_PAGESIZE')} {os.sysconf('SC_CLK_TCK')}"
    for rev in REVISIONS:
        lock = historical(rev, 'Cargo.lock')
        (work / 'Cargo.lock').write_text(lock)
        previous = None
        for package in ('ark-config', 'ark-api'):
            features = selection(work, rev, package, lock)
            if features != previous:
                binary = probe(work, features)
                previous = features
            fallback = run([binary, 'fallback'], work)
            if fallback != expected:
                raise RuntimeError(f'仅禁用 PR_GET_AUXV：{fallback} != {expected}')
            if rev == FIX:
                actual = run([binary, 'restricted'], work)
                if actual != expected:
                    raise RuntimeError(f'双重限制：{actual} != {expected}')
            else:
                check_panic(run([binary, 'restricted'], work, 101))
                actual = 'auxv.rs:269 panic'
                if package == 'ark-config':
                    check_translations(binary, work)
            print('Engine-018', rev, package, features, 'fallback:', fallback, 'restricted:', actual)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(prefix='auxv-') as temp:
        main(Path(temp).resolve())
