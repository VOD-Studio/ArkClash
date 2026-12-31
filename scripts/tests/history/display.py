"""只在明确标为无个人数据的本地模拟器上装包、输入和截帧。"""
from pathlib import Path
import json
import os
import re
import subprocess
import tempfile
import time


APP = 'com.vodstudio.arkclash'
WIDTH = 1320
_target = None
_height = None


def connect(target, height):
    global _target, _height
    if not __debug__:
        raise RuntimeError('禁止关闭断言')
    if not re.fullmatch(r'127\.0\.0\.1:\d+', target) or os.environ.get('ARK_DISPOSABLE_PHONE') != target:
        raise ValueError('仅对独立空白模拟器设置 ARK_DISPOSABLE_PHONE=HDC_TARGET=127.0.0.1:端口')
    _target = target
    if shell('param', 'get', 'const.product.name') != 'emulator' or shell('param', 'get', 'const.product.cpu.abilist') != 'x86_64':
        raise RuntimeError('拒绝非独立 x86_64 模拟器')
    _height = height


def hdc(*args):
    return subprocess.check_output([os.environ['HDC'], '-t', _target, *args], timeout=25, text=True).strip()


def shell(*args):
    return hdc('shell', *args)


def install(hap):
    if not hap.is_file():
        raise FileNotFoundError(hap)
    shell('aa', 'force-stop', APP)
    if 'install bundle successfully' not in hdc('install', '-r', str(hap.resolve())):
        raise RuntimeError('独立模拟器安装失败')


def start():
    shell('power-shell', 'wakeup')
    if 'start ability successfully' not in shell('aa', 'start', '-a', 'EntryAbility', '-b', APP, '-W'):
        raise RuntimeError('EntryAbility 启动失败')


def ui(*args):
    result = shell('uitest', 'uiInput', *map(str, args))
    if 'No Error' not in result:
        raise RuntimeError('uiInput 失败')


def tap(x, y):
    ui('click', x, y)


def buttons():
    path = f'/data/local/tmp/ark-qa-{os.getpid()}.json'
    try:
        shell('uitest', 'dumpLayout', '-p', path)
        nodes = [json.loads(shell('cat', path))]
        values = []
        while nodes:
            node = nodes.pop()
            attr = node.get('attributes', {})
            if attr.get('type') == 'Button':
                rect = tuple(map(int, re.findall(r'-?\d+', attr['bounds'])))
                values.append((rect, attr.get('id', ''), attr.get('enabled') == 'true'))
            nodes.extend(node.get('children') or [])
        return sorted(values)
    finally:
        shell('rm', '-f', path)


def bounds():
    return [b[0] for b in buttons()]


def ready(predicate, operation, read=bounds):
    end = time.monotonic() + 10
    while True:
        values = read()
        if predicate(values):
            return values
        if time.monotonic() > end:
            raise RuntimeError(f'未进入目标画面：{operation}；按钮：{values}')


def image():
    tmp = f'/data/local/tmp/ark-qa-{os.getpid()}.jpeg'
    with tempfile.TemporaryDirectory() as td:
        file = Path(td) / 'frame.jpeg'
        try:
            shell('snapshot_display', '-f', tmp)
            hdc('file', 'recv', tmp, str(file))
        finally:
            shell('rm', '-f', tmp)
        shape = subprocess.check_output(['magick', 'identify', '-format', '%wx%h', str(file)], text=True)
        if shape != f'{WIDTH}x{_height}':
            raise RuntimeError(f'当前分辨率 {shape}，需要 {WIDTH}×{_height}')
        return subprocess.check_output(['magick', str(file), '-depth', '8', 'rgb:-'])


def positions(left, top, right, bottom, step=1):
    for y in range(top, bottom, step):
        yield from range(3 * (WIDTH * y + left), 3 * (WIDTH * y + right), 3 * step)
