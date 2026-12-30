#!/usr/bin/env python3
"""在隔离归档中用最后仍含这些 Go 修复的分支运行；不把旧内核装回产品。"""
from pathlib import Path
import argparse, json, re, shutil, subprocess, tempfile

HERE = Path(__file__).resolve().parent
ROOT = Path.cwd()
BASE = '32cbfe8b'
records = json.loads((HERE / 'legacy.json').read_text())

def make(root, *args):
    return subprocess.check_output(['make', '-f', 'Makefile', '-f', str(HERE/'legacy.mk'), *args], cwd=root, text=True)

def setup(root):
    (root/'.toolchain').mkdir()
    for d in (ROOT/'.toolchain').glob('quickjs-hidden-v1-0.12.2-*'):
        shutil.copytree(d, root/'.toolchain'/d.name)
    archive = subprocess.check_output(['git', 'archive', BASE, '.go-version', 'Makefile', 'core/internal', 'core/go.sum', 'core/go.mod', 'core/arkclash.h', 'scripts/core', 'scripts/tests/mihomo'])
    subprocess.run(['tar', '-xf', '-'], input=archive, cwd=root, check=True)
    make(root, 'prepare-replay')

def check(root, keys):
    out = ROOT / 'dist/history-runs'; out.mkdir(parents=True, exist_ok=True)
    failed = 0
    for c in records:
        if keys and c['key'] not in keys: continue
        test = c['test']
        args = ['make','-f','Makefile','-f', str(HERE/'legacy.mk'), 'go-replay','PKG='+c['pkg'],'TEST='+test, 'TAGS='+c.get('tags','')]
        clean = subprocess.run(args,cwd=root,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
        (out/(c['key']+'.green')).write_text(clean.stdout)
        if clean.returncode or f'--- PASS: {test} (' not in clean.stdout:
            failed += 1; print(c['key'],'baseline failed',flush=True); continue
        source = root/c['file']
        before = source.read_text()
        assert before.count(c['before'])==1, c['key']
        with tempfile.TemporaryDirectory() as temp:
            overlay = Path(temp)/source.name
            overlay.write_text(before.replace(c['before'],c['after']))
            command = ['bwrap','--bind','/','/','--dev-bind','/dev','/dev','--die-with-parent','--ro-bind',str(overlay),str(source),'--']
            broken = subprocess.run(command+args,cwd=root,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
        log = broken.stdout
        (out/(c['key']+'.red')).write_text(log)
        caught = broken.returncode != 0 and f'--- FAIL: {test} (' in log and re.search(r'\w+_test.go:\d+: ', log) is not None and not re.search('panic:|fatal error:|build failed',log)
        print(c['key'], 'caught' if caught else 'check', test,flush=True)
        if not caught: failed += 1
    return failed

if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('keys',nargs='*')
    args=ap.parse_args()
    if set(args.keys) - {c['key'] for c in records}:
        ap.error('指定的 Go 回放编号不存在')
    (ROOT/'.toolchain').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT/'.toolchain') as d:
        root=Path(d); setup(root); raise SystemExit(check(root,args.keys))
