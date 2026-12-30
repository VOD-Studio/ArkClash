#!/usr/bin/env python3
"""从 ArkClash 根目录运行。用只读文件挂载重放，不改 Git 工作区、子模块和原来的 Rust 编译缓存。"""
from pathlib import Path
import argparse, concurrent.futures, json, os, re, shutil, subprocess, sys, tempfile, time

HERE = Path(__file__).resolve().parent
ROOT = Path.cwd()
RUNS = ROOT / 'dist/history-runs'

def cases():
    with (HERE / 'cases.jsonl').open(encoding='utf-8') as stream:
        for line in stream:
            yield json.loads(line)

def native(c):
    return c['suite'].startswith(('ark-', 'arkstore', 'arkclash'))

def overlay(c):
    changed = {}
    for item in [c, *c.get('more', [])]:
        f = item.get('file', c['file'])
        path = (ROOT/f).resolve()
        if not path.is_relative_to(ROOT) or not path.is_file():
            raise ValueError('路径不存在: ' + f)
        if 'rev' in item:
            source = Path(item.get('was',f))
            repo = ROOT
            if item.get('mahoro'):
                repo = ROOT/'third_party/mahoro'
                source = source.relative_to('third_party/mahoro')
            changed[f] = subprocess.check_output(['git', 'show', item['rev']+':'+str(source)], text=True, cwd=repo)
            if path.read_text() == changed[f] and not c.get('positive'):
                raise ValueError('历史输入与当前版本相同: ' + f)
            continue
        src = changed.get(f)
        if src is None:
            src = path.read_text()
        old = item['before']
        new = item['after']
        n = src.count(old)
        if not old or n != item.get('count', 1) or new == old:
            raise ValueError(f'{f}: 匹配 {n} 次: {old[:75]!r}')
        changed[f] = src.replace(old, new)
    return changed

def classify(c, rc, out):
    if rc == 0:
        return 'survived', ''
    if c.get('lint'):
        if c['lint'] == 'arkts':
            for part in out.split(c['file']+'(')[1:]:
                diagnostic = re.split(r'\n[/\\]',part,maxsplit=1)[0]
                if any('error' in line.lower() and c['expect'] in line for line in diagnostic.splitlines()):
                    return 'failed-test', c['expect']
        elif c['file']+':' in out and c['expect'] in out:
            return 'failed-test', c['expect']
        return 'error', ''
    if native(c):
        fails = re.findall(r'^test (\S+) \.\.\. FAILED$', out, re.M)
        for name in fails:
            if c['expect'] not in name: continue
            for test, where, why in re.findall(r"^thread '([^']+)'[^\n]*panicked at (.+):\n([^\n]+)",out,re.M):
                if name != test or 'Elapsed(())' in why: continue
                if '/tests/' in where or '/tests.rs:' in where or '/src/' in where:
                    if 'assertion' in why or c.get('reject', '\0') in why:
                        return 'failed-test', name
    else:
        fails = re.findall(r'^\s*(?:not ok \d+ - |✖ )(.+?)\s*$', out, re.M)
        for block in out.partition('✖ failing tests:')[2].split('test at scripts/tests/'):
            title = re.search(r'^✖ (.+)$', block, re.M)
            if title and c['expect'] in title[1]:
                if 'ERR_ASSERTION' in block or c.get('reject', '\0') in block:
                    return 'failed-test', title[1]
        entry = '/scripts/tests/' + c['suite'] + '.test.mjs:'
        messages = re.findall(r'^AssertionError \[ERR_ASSERTION\]: (.+)$', out, re.M)
        if messages and entry in out and c['expect'] in messages[0]:
            return 'failed-test', messages[0]
    return ('review' if fails else 'error'), ' | '.join(fails[:3])[:300]

def run(c, target=None, cargo=None):
    key = c['key']
    started = time.monotonic()
    status = 'error'
    detail = log = ''
    rc = None
    try:
        content = overlay(c)
        with tempfile.TemporaryDirectory(prefix='ark-replay-') as tmp:
            cmd = ['bwrap', '--bind', '/', '/', '--dev-bind', '/dev', '/dev', '--die-with-parent']
            env = dict(os.environ, SKIP_OHPM='1', NO_COLOR='1', CARGO_TERM_COLOR='never', PYTHONDONTWRITEBYTECODE='1')
            if native(c):
                cmd += ['--bind', str(target), str(ROOT/'core/rust/target')]
                env['PATH'] = str(cargo) + ':' + env['PATH']
                env['ARK_TEST_FILTER'] = c['expect']
                env['ARK_TEST_BINARY'] = c.get('binary','')
                make = ['make','test','TESTS=rust','RUST_PACKAGE='+c['suite']]
            elif c.get('lint'):
                make = ['make','lint','CHECKS='+c['lint']]
            else:
                make = ['make','test','TESTS='+c['suite']]
                if c['suite'] not in ('dashboard', 'probe-client', 'service-rules'):
                    pattern = re.sub(r'([\\.^$|?*+(){}\[\]])', r'\\\1', c['expect'])
                    env['NODE_OPTIONS'] = '--test-name-pattern=' + json.dumps(pattern,ensure_ascii=False)
            mounted = {}
            for path,text in content.items():
                dest = (target/'overlay' if target else Path(tmp))/path
                dest.parent.mkdir(exist_ok=True,parents=True)
                dest.write_text(text)
                shutil.copymode(ROOT/path,dest)
                mounted[path] = dest
            if target:
                # 还原前一轮的输入时也更新时间戳，不能让 Cargo 用时间较新的变异产物跳过重编。
                mounted = {str(p.relative_to(target/'overlay')): p for p in (target/'overlay').rglob('*') if p.is_file()}
            for path,p in mounted.items():
                cmd += ['--ro-bind', str(p), str(ROOT/path)]
            try:
                proc = subprocess.run(cmd+['--']+make,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,env=env,timeout=900 if target or c.get('lint') else 90)
                log = proc.stdout.decode(errors='replace')
                rc = proc.returncode
                status,detail = classify(c,rc,log)
                if c.get('positive') and rc == 0:
                    if native(c):
                        seen = any(c['expect'] in name for name in re.findall(r'^test (\S+) \.\.\. ok$',log,re.M))
                    elif c['suite'] in ('dashboard', 'probe-client', 'service-rules'):
                        seen = re.search(r'(?:ℹ pass |# pass )[1-9]',log)
                    else:
                        seen = any(c['expect'] in name for name in re.findall(r'^\s*(?:ok \d+ - |✔ )(.+?)\s*$',log,re.M))
                    status = 'passed-test' if seen else 'no-test'
            finally:
                if target:
                    for path in content:
                        shutil.copyfile(ROOT/path,mounted[path])
    except Exception as e:
        detail = repr(e)
    result = dict(key=key,ids=c['ids'],suite=c['suite'],expect=c['expect'],status=status,detail=detail,rc=rc,seconds=round(time.monotonic()-started,2))
    (RUNS/(key+'.log')).write_text(log)
    (RUNS/(key+'.json')).write_text(json.dumps(result,ensure_ascii=False))
    print(key, status, c['suite'], result['seconds'], detail[:120], flush=True)
    return result

def execute(c, target=None, cargo=None):
    if 'pair' not in c:
        return run(c,target,cargo)
    bad = run(c,target,cargo)
    if bad['status'] != 'failed-test':
        return bad
    good = dict(c, key=c['key']+'.restored', positive=True, rev=c['pair'])
    good['more'] = [dict(item,rev=c['pair']) for item in c.get('more',[])]
    result = run(good,target,cargo)
    if result['status'] != 'passed-test':
        bad['status'] = 'control-failed'
        (RUNS/(c['key']+'.json')).write_text(json.dumps(bad,ensure_ascii=False))
    return bad

def run_rust(group):
    cargo = shutil.which('cargo')
    (ROOT/'.toolchain').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='regression-',dir=ROOT/'.toolchain') as name:
        work = Path(name)
        target = work/'target';target.mkdir();(target/'overlay').mkdir()
        old = ROOT/'core/rust/target/debug'
        if old.is_dir():
            copied = subprocess.run(['cp','-a','--reflink=always',str(old),str(target)],stderr=subprocess.DEVNULL)
            if copied.returncode:
                shutil.rmtree(target/'debug',ignore_errors=True)
        tools = work/'bin';tools.mkdir()
        shim = tools/'cargo'
        shim.write_text('''#!/bin/bash
if [[ $1 == test ]]; then
  case "$ARK_TEST_BINARY" in
    lib) set -- "$@" --lib;;
    '') ;;
    *) set -- "$@" --test "$ARK_TEST_BINARY";;
  esac
  set -- "$@" "$ARK_TEST_FILTER"
fi
exec "'''+cargo+'''" "$@"
''')
        shim.chmod(0o755)
        return [execute(c,target,tools) for c in group]

def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('match',nargs='*',help='用例键、短提交号或模块名。默认全部')
    ap.add_argument('-j',type=int,default=4)
    ap.add_argument('--native',action='store_true');ap.add_argument('--node',action='store_true')
    opt = ap.parse_args()
    if not (ROOT/'core/rust/Cargo.toml').is_file() or not shutil.which('bwrap'):
        sys.exit('需要 ArkClash 根目录、Linux 和 bubblewrap。')
    RUNS.mkdir(parents=True, exist_ok=True)
    selected = []
    wanted = set(opt.match)
    missing = wanted.copy()
    for c in cases():
        names = {c['key'], c['suite'], c['key'].split('-')[0], *c['ids'].split()}
        missing.difference_update(names)
        if not wanted or not wanted.isdisjoint(names):
            selected.append(c)
    if missing:
        sys.exit('未知回放条件：' + ' '.join(sorted(missing)))
    js = [] if opt.native else [c for c in selected if not native(c)]
    rust = [] if opt.node else [c for c in selected if native(c)]
    if not js and not rust: sys.exit('没有匹配的用例。')
    with concurrent.futures.ThreadPoolExecutor(opt.j+1) as pool:
        task = pool.submit(run_rust, sorted(rust,key=lambda c:(c['suite'],c['file']))) if rust else None
        results = list(pool.map(execute,js))
        if task: results.extend(task.result())
    caught = sum(c['status'] == 'failed-test' for c in results)
    print(f'按目标断言捕获 {caught}/{len(results)} 个反例；passed-test 表示历史修复版通过。')
    if caught != len(results): sys.exit(1)

if __name__ == '__main__': main()
