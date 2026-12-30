"""仅限独立无配置的 API 26 x86_64 英文手机模拟器，1320×2232、浅色默认主题、系统键盘已完成首次设置。"""
from pathlib import Path
import json, os, re, shutil, subprocess, sys, tempfile, time

scene, target = sys.argv[1:]
app = 'com.vodstudio.arkclash'
size = (1320, 2232)
if not re.fullmatch(r'127\.0\.0\.1:\d+', target) or scene not in ('before', 'after', 'current'):
    sys.exit('指定独立模拟器 HDC_TARGET=127.0.0.1:端口，SCENE=before、after 或 current')

def run(*args):
    return subprocess.check_output(args, timeout=25, text=True).strip()

def hdc(*args):
    return run(os.environ['HDC'], '-t', target, *args)

def shell(*args):
    return hdc('shell', *args)

def ui(*args):
    result = shell('uitest', 'uiInput', *map(str, args))
    if 'No Error' not in result: raise RuntimeError('uiInput')

def tap(x, y):
    ui('click', x, y)

def bounds():
    path = f'/data/local/tmp/ark-qa-{os.getpid()}.json'
    try:
        shell('uitest', 'dumpLayout', '-p', path)
        nodes = [json.loads(shell('cat', path))]
        buttons = []
        while nodes:
            node = nodes.pop()
            attr = node.get('attributes', {})
            if attr.get('type') == 'Button':
                buttons.append(tuple(map(int, re.findall(r'-?\d+', attr['bounds']))))
            nodes.extend(node.get('children') or [])
        return sorted(buttons)
    finally:
        shell('rm', '-f', path)

def ready(predicate, operation):
    end = time.monotonic() + 10
    while True:
        values = bounds()
        if predicate(values): return values
        if time.monotonic() > end: raise RuntimeError('未进入目标画面：' + operation)

def image():
    tmp = f'/data/local/tmp/ark-qa-{os.getpid()}.jpeg'
    with tempfile.TemporaryDirectory() as td:
        file = Path(td)/'frame.jpeg'
        try:
            shell('snapshot_display', '-f', tmp)
            hdc('file', 'recv', tmp, str(file))
        finally:
            shell('rm', '-f', tmp)
        if run('magick', 'identify', '-format', '%wx%h', str(file)) != '1320x2232':
            raise RuntimeError('需要 1320×2232 的测试机')
        return subprocess.check_output(['magick', str(file), '-depth', '8', 'rgb:-'])

def positions(left, top, right, bottom, step=1):
    for y in range(top, bottom, step):
        yield from range(3*(size[0]*y+left), 3*(size[0]*y+right), 3*step)

def blue(frame, *rect):
    return sum(frame[p+2]-frame[p] > 110 for p in positions(*rect))

def distance(a, b, rect):
    return sum(abs(a[p]-b[p]) > 60 for p in positions(*rect, 3))

def profiles():
    tap(750, 2076)
    ready(lambda v: (523,1421,797,1553) in v, '空配置')

def add():
    tap(1210, 200)
    return ready(lambda v: len([b for b in v if b[2]-b[0] > 1190 and b[1] > 1250]) == 5, '五个添加入口')

def link():
    rows = add()
    row = [b for b in rows if b[2]-b[0] > 1190 and b[1] > 1250][1]
    tap(475, (row[1]+row[3])//2)
    def confirm(v): return next((b for b in v if b[0] > 1120 and 150 < b[1] < 400), None)
    buttons = ready(lambda v: confirm(v) is not None and len(v) >= 4, '导入表单')
    x,y,r,b = confirm(buttons)
    rect = x+16,y+19,r-16,b-19
    blank = blue(image(), *rect)
    ui('inputText', 930, b+358, 'https://fixture.invalid/list')
    ready(lambda v: confirm(v) is not None, '输入后确认按钮')
    filled = blue(image(), *rect)
    print('confirm', scene, blank, filled, flush=True)
    assert blank < 24, '空白确认不应高亮'
    assert filled > 100, '有效输入后确认标记仍不可辨认'

def web_editor():
    add()
    tap(500, 2070)
    ready(lambda v: any(1660 < y < 1760 and x > 450 for x,y,_,_ in v), '自定义配置')
    tap(684, 1761)
    ready(lambda v: len([b for b in v if 330 < b[1] < 408]) >= 5, '源码工具栏')
    end = time.monotonic() + 15
    while True:
        ready_frame = image()
        if blue(ready_frame, 156, 636, 443, 866) > 160: break
        if time.monotonic() > end: raise RuntimeError('未完成 YAML 着色')
    edge = (46, 718, 60, 1190)
    tap(434, 862)
    bounds()
    focused = image()
    unfocused, active = blue(ready_frame, *edge), blue(focused, *edge)
    print('ArkWeb focus', unfocused, active, flush=True)
    assert unfocused < 25 and active > 600, '编辑器聚焦后缺少可见边界'
    tap(1232, 1362)
    bounds()
    tap(98, 244)
    ready(lambda v: any(1660 < y < 1760 and x > 450 for x,y,_,_ in v), '返回配置')
    tap(100, 247)
    ready(lambda v: (523,1421,797,1553) in v, '关闭草稿')

def tools():
    tap(937, 2104)
    ready(lambda v: len(v) == 1 and v[0][0] > 1000, '工具页')
    initial = image()
    ui('swipe', 682, 1630, 696, 613, 950)
    bounds()
    scrolled = image()
    ui('swipe', 666, 490, 680, 2018, 1900)
    bounds()
    restored = image()
    header = (52,150,292,245)
    first_row = (82,390,750,553)
    changed = distance(initial, scrolled, first_row)
    returned = distance(initial, restored, first_row)
    title = distance(initial, scrolled, header)
    print('scroll', changed, returned, title, flush=True)
    assert changed > 170 and returned < changed / 5 and title < 100, '工具标题漂移或回顶未恢复首行'
    tap(352,493)
    controls = ready(lambda v: len(v) == 3 and any(b[0] < 100 for b in v), '诊断二级页')
    assert all(y >= 110 and b-y >= 100 and r-x >= 100 for x,y,r,b in controls), '诊断按钮未避让系统区域或触区过窄'
    assert all(a[2] < b[0] for a,b in zip(controls,controls[1:])), '诊断按钮重叠'
    tap(108, 158)
    ready(lambda v: len(v) == 1 and v[0][0] > 1000, '返回按钮上缘命中')

def package(work):
    root = Path.cwd()
    rev = {'before': 'a6cb1f8e^', 'after': 'a6cb1f8e'}[scene]
    source = Path('entry/src/main/ets/features/profiles/ProfileSheetHeader.ets')
    file = work / source.name
    file.write_bytes(subprocess.check_output(['git', 'show', rev + ':' + str(source)]))
    cmd = ['bwrap', '--bind', '/', '/', '--dev-bind', '/dev', '/dev', '--die-with-parent']
    shutil.copytree('entry', work / 'entry', ignore=shutil.ignore_patterns('build', '.cxx', '.test'), symlinks=True, dirs_exist_ok=True)
    for d in ['dist', 'entry', '.hvigor']:
        (work / d).mkdir(parents=True, exist_ok=True)
        cmd.extend(['--bind', str(work / d), str(root / d)])
    cmd.extend(['--ro-bind', str(file), str(root / source), '--', 'make', 'hap', 'ABI=x86_64', 'SKIP_PREP=1'])
    subprocess.run(cmd, cwd=root, check=True, env=dict(os.environ, MAKEFLAGS=''))
    return work / 'dist'

if shell('param','get','const.product.name') != 'emulator' or shell('param','get','const.product.cpu.abilist') != 'x86_64':
    sys.exit('拒绝非独立 x86_64 模拟器')
if os.environ.get('ARK_DISPOSABLE_PHONE') != target:
    sys.exit('只对无个人数据的独立测试机设置 ARK_DISPOSABLE_PHONE=对应地址')
with tempfile.TemporaryDirectory() as work:
    dist = Path('dist') if scene == 'current' else package(Path(work))
    hap = dist / 'ArkClash-0.7.4-debug-x86_64-unsigned.hap'
    assert hap.is_file()
    shell('aa','force-stop',app)
    assert 'install bundle successfully' in hdc('install','-r',str(hap.resolve()))
shell('power-shell','wakeup')
assert 'start ability successfully' in shell('aa','start','-a','EntryAbility','-b',app,'-W')
ready(lambda v: any(b[2]-b[0]>850 and b[1] < 730 for b in v), '首页')
if scene == 'current': tools()
profiles()
if scene == 'current': web_editor()
try:
    link()
except AssertionError as e:
    if scene != 'before' or str(e) != '有效输入后确认标记仍不可辨认': raise
    print('命中历史问题：', str(e))
else:
    assert scene != 'before', '旧版未复现，不能报告为有效历史证据'
print('passed', scene)
