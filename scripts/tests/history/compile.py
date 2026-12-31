"""用 SDK 构建历史 UI；禁止把其他编译错误当成捕获。需先准备本版 x86_64 的原生库和编辑器。"""
from pathlib import Path
import re, tempfile
from ui_build import build, extract

def package(rev):
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        extract(rev, work)
        return build(work, rev)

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
