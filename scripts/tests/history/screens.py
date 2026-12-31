"""API 26 Pura 90 独立模拟器：对同一应用中的历史组件施加相同的输入。"""
import sys
import tempfile
from pathlib import Path

import screen_home
import screen_navigation
from display import connect, install, start
from ui_build import build, extract


SCENES = {
    'sheets': ('f6d7a40a', screen_home.sheets, screen_home.check_sheets),
    'run': ('d3349fad', screen_home.run_button, screen_home.check_run),
    'readings': ('bc0869b1', screen_home.readings, screen_home.check_readings),
    'mask': ('bc0869b1', screen_home.mask, screen_home.check_mask),
    'resources': ('1f1f57bb', screen_navigation.resources, screen_navigation.check_resources),
    'diagnostics': ('abcc6441', screen_navigation.diagnostics, screen_navigation.check_diagnostics),
    'gutter': ('7d3fb38e', screen_navigation.gutter, screen_navigation.check_gutter),
}


def play(name):
    rev, mount, check = SCENES[name]
    with tempfile.TemporaryDirectory(prefix='history-ui-') as tmp:
        work = Path(tmp)
        ets = extract(rev, work)
        mount(ets)
        code, log = build(work, 'screen-' + name)
        if code or 'BUILD SUCCESSFUL' not in log:
            raise RuntimeError(name + ' 编译失败：\n' + log[-3500:])
        hap, = (work / 'dist').glob('*-debug-x86_64-unsigned.hap')
        install(hap)
    start()
    check()
    print(name, 'passed', flush=True)


if __name__ == '__main__':
    connect(sys.argv[1], 2856)
    names = sys.argv[2:] or SCENES
    unknown = set(names) - SCENES.keys()
    if unknown:
        raise ValueError(f'没有场景 {sorted(unknown)}，可选 {list(SCENES)}')
    for name in names:
        play(name)
