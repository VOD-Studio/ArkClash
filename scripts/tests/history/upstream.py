"""重放 ArkClash 引用的两个 Mahoro 修复；只使用本地 Git 和已缓存的依赖。"""
from pathlib import Path
import os
import re
import subprocess
import tempfile

ROOT = Path.cwd()
REPO = ROOT / 'third_party/mahoro'
LOGS = ROOT / 'dist/history-runs'


def git(*args):
    return subprocess.check_output(['git', '-C', REPO, *args], text=True)


def extract(rev, work):
    # 归档保留提交时间会让共享的 Cargo 缓存误把修复前后的文件当成同一次构建。
    with subprocess.Popen(['git', '-C', REPO, 'archive', rev], stdout=subprocess.PIPE) as archive:
        subprocess.run(['tar', '-xm', '-C', work], stdin=archive.stdout, check=True)
        if archive.wait():
            raise RuntimeError('无法读取 Mahoro 提交 ' + rev)


def compare(root, sha, package, features, binary, cases):
    fixture = Path('crates') / package / 'tests' / (binary + '.rs')
    published = git('show', f'{sha}:{fixture}')
    for fixed in [False, True]:
        rev = sha if fixed else sha + '^'
        work = root / rev
        work.mkdir()
        extract(rev, work)
        if not fixed:
            # 两版执行同一批新增测试。旧版测试适配器的结构体还没有新增的字段。
            field = '                destination_is_resolved: true,\n'
            if package == 'mahoro-api':
                assert published.count(field) == 1
                published = published.replace(field, '')
            (work / fixture).write_text(published)
        for key, test, pattern in cases:
            args = ['cargo', 'test', '--locked', '--offline', '-p', package]
            if features:
                args.extend(['--features', features])
            args.extend(['--test', binary, '--', '--exact', test])
            log = LOGS / (key + ('.green' if fixed else '.red'))
            with log.open('w') as output:
                result = subprocess.run(args, cwd=work, stdout=output, stderr=subprocess.STDOUT)
            text = log.read_text()
            if fixed:
                ok = result.returncode == 0 and f'test {test} ... ok' in text
            else:
                ok = (result.returncode == 101 and f'test {test} ... FAILED' in text
                      and f"thread '{test}'" in text and re.search(pattern, text))
            if not ok:
                raise RuntimeError(f'{key} {rev} 未命中指定结果，见 {log.relative_to(ROOT)}')
            print(key, rev, 'green' if fixed else 'red', test, flush=True)


LOGS.mkdir(parents=True, exist_ok=True)
(ROOT / '.toolchain').mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(prefix='mahoro-history-', dir=ROOT / '.toolchain') as temp:
    work = Path(temp)
    os.environ.update(CARGO_TARGET_DIR=str(work / 'target'), CARGO_PROFILE_TEST_DEBUG='0',
                      CARGO_INCREMENTAL='0', CARGO_TERM_COLOR='never')
    compare(work, 'f76ef9b3', 'mahoro-api', '', 'connection_traces', [
        ('Upstream-001', 'fakeip_connections_report_the_dial_target_without_an_ip_rule',
         r'left: (?:String\(""\)|Null)\s+right: "127\.0\.0\.1"'),
        ('Upstream-002', 'udp_domain_via_proxy_separates_the_resolved_target_from_the_relay',
         r'left: None\s+right: Some\(192\.0\.2\.7\)'),
    ])
    compare(work, 'a8336f49', 'mahoro-outbound', 'embed,proto-tailscale', 'embed_tailscale', [
        ('Upstream-003', 'tailscale_login_shares_the_dial_generation_and_survives_a_caller_timeout',
         r'failed node retained its snapshot source: Elapsed'),
    ])
