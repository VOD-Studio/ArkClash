"""用 SDK 构建历史 UI；禁止把其他编译错误当成捕获。需先准备本版 x86_64 的原生库和编辑器。"""
from pathlib import Path
import os, re, shutil, subprocess, tempfile
from process_group import capture

root = Path.cwd()
out = root/'dist/history-runs'
out.mkdir(parents=True, exist_ok=True)

def package(rev):
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        module = work/'entry'
        shutil.copytree('entry',module,ignore=shutil.ignore_patterns('build','.cxx','.test'),symlinks=True)
        src = module/'src/main'
        shutil.rmtree(src/'ets')
        for folder in (src/'resources').iterdir():
            if folder.is_dir() and folder.name != 'rawfile':
                shutil.rmtree(folder)
        data = subprocess.check_output(['git','archive',rev,'entry/src/main/ets','entry/src/main/module.json5','entry/src/main/resources',':(exclude)entry/src/main/resources/rawfile'])
        subprocess.run(['tar','xf','-'],cwd=work,input=data,check=True)
        cmd = ['bwrap','--bind','/','/','--dev-bind','/dev','/dev','--die-with-parent']
        for folder in ('entry','.hvigor','dist'):
            (work/folder).mkdir(exist_ok=True)
            cmd += ['--bind', str(work/folder),str(root/folder)]
        r = capture(cmd + ['--', 'make', 'hap', 'ABI=x86_64', 'SKIP_PREP=1'],
                    env=dict(os.environ, MAKEFLAGS=''), text=True, timeout=220)
        (out/(rev+'.log')).write_text(r.stdout)
        return r.returncode,re.sub(r'\x1b\[[0-9;]+m','',r.stdout)

for rev in ['f0eab17e','5dc63df9']:
    ok = True
    for sha in [rev+'^',rev]:
        rc, log = package(sha)
        if rev == 'f0eab17e':
            found = bool(rc and re.search(r"Property 'bgColor' does not exist on type 'PasteButtonAttribute'.*AccessControlPage\.ets:",log) and re.search(r"Cannot find name 'SettingsSection'.*AccessControlPage\.ets:",log))
        else:
            found = bool(not rc and re.search(r'ScrollControls\.ets[\s\S]{0,400}@BuilderParam',log))
        expected = found if sha != rev else (rc==0 and not found and 'BUILD SUCCESSFUL' in log)
        if not expected: ok = False
        print(sha, 'matched' if expected else 'unexpected', rc, flush=True)
    if not ok: raise SystemExit(1)
