"""历史组件装配与 UI 操作，断言只针对运行结果，不用源码文本判通过。"""
import subprocess
from display import buttons, positions, ready, tap


def source(rev, part):
    blob = f'{rev}:entry/src/main/ets/{part}.ets'
    return subprocess.check_output(['git', 'show', blob], text=True)


def replace_once(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f'无法唯一装配历史夹具：{before}')
    return text.replace(before, after)


def mount(ets, imports, data, body):
    (ets / 'pages/Index.ets').write_text(imports + '''
@Entry
@ComponentV2
struct Index {
''' + data + '''
  build() {
    Column() {
''' + body + '''
    }
    .width('100%').height('100%').padding({ top: 64 }).backgroundColor(Color.White)
  }
}
''')


def identified(name, rows):
    return next((b for b, key, _ in rows if key == name), None)


def locate(name):
    rows = ready(lambda items: identified(name, items), name, buttons)
    return identified(name, rows)


def press(rect):
    left, top, right, bottom = rect
    tap((left + right) // 2, (top + bottom) // 2)


def click(name):
    press(locate(name))


def region_delta(a, b, box):
    # 比较同一块文字或形状，忽略 JPEG 的低幅量化噪声。
    return sum(abs(a[p] - b[p]) > 40 for p in positions(*box, 2))
