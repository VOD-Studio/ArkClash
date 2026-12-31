"""对同一版 ArkUI 引擎输入旧、新组件；版本差异来自历史 Git 对象。"""
from statistics import median

from display import WIDTH, buttons, image, positions, ready, tap, ui
from screen_case import click, identified, locate, mount, press, region_delta, replace_once, source


def home(ets, rev, names, adapt=None):
    imports = ''
    for name in names:
        part = 'features/home/' + name
        for suffix, prefix in [('', ''), ('^', 'Old')]:
            text = source(rev + suffix, part)
            if adapt:
                text = adapt(text, prefix, name)
            (ets / f'features/home/{prefix}{name}.ets').write_text(text)
            imports += f"import {{ {name} as {prefix}{name} }} from '../features/home/{prefix}{name}';\n"
    return imports


CARDS = ['DashboardMemory', 'DashboardVpn', 'DashboardConnections', 'DashboardServices', 'DashboardStatus']


def sheets(ets):
    def content(text, prefix, name):
        # 在原 Details 加一个可操作的读数，读写所在卡片的 @Local；不改绑定、标题或卡片点击。
        text = replace_once(text, '  Details() {', '''  Details() {
    Button('Sample ' + this.samples).id('sample-' + this.samples).onClick((): void => { this.samples++; })''')
        return replace_once(text, '  @Local details:', '''  @Local samples: number = 0;
  @Event opened: () => void = (): void => {};

  @Monitor('details')
  observeDetails(): void {
    if (this.details) { this.opened(); }
  }

  @Local details:''')

    imports = home(ets, 'f6d7a40a', CARDS, content)
    body = '''
      Row({ space: 4 }) {
        Button('Prior').id('prior').onClick((): void => { this.old = true; })
        Button('Fixed').id('fixed').onClick((): void => { this.old = false; })
        Button('Next').id('next').onClick((): void => { this.index++; })
      }.height(56)
      Button('Card ' + this.index).id('card-' + this.index + '-' + this.opens).width(220).height(40)
'''
    for index, name in enumerate(CARDS):
        body += f'''      if (this.index === {index}) {{
        if (this.old) {{
          Old{name}({{ opened: (): void => {{ this.opens++; }} }})
        }} else {{
          {name}({{ opened: (): void => {{ this.opens++; }} }})
        }}
      }}
'''
    mount(ets, imports, '''  @Local old: boolean = false;
  @Local opens: number = 0;
  @Local index: number = 0;''', body)


def check_sheets():
    opens = 0
    for i, name in enumerate(CARDS):
        for previous in (True, False):
            click('prior' if previous else 'fixed')
            marker = locate(f'card-{i}-{opens}')
            for sample in range(2):
                if name == 'DashboardStatus':
                    # 地址在国旗按钮右侧，垂直居中。不能误点国旗刷新或最右侧启停。
                    flag, = [r for r, _, _ in buttons() if r[2] - r[0] == 168 and r[1] > marker[3]]
                    tap(flag[2] + 90, (flag[1] + flag[3]) // 2)
                else:
                    tap(286, marker[3] + 97)
                opens += 1
                locate(f'card-{i}-{opens}')
                if previous:
                    # 同一宿主必须已观察到 details 从假变真。未点击、未响应或进程退出均不算复现。
                    rows = buttons()
                    assert not any(k.startswith('sample-') for _, k, _ in rows), (name, rows)
                    assert identified(f'card-{i}-{opens}', rows)
                    print('Sheet', name, 'prior: details=true, no body', flush=True)
                    break
                click(f'sample-{sample}')
                locate(f'sample-{sample + 1}')
                ui('keyEvent', 'Back')
                ready(lambda rows: not any(k.startswith('sample-') for _, k, _ in rows), '关闭详情', buttons)
                print('Sheet', name, 'fixed: observed', sample + 1, flush=True)
        if i < len(CARDS) - 1:
            click('next')


def run_button(ets):
    def link(text, prefix, name):
        if name == 'DashboardStatus' and prefix:
            return replace_once(text, "from './DashboardRunButton'", "from './OldDashboardRunButton'")
        return text

    imports = home(ets, 'd3349fad', ['DashboardRunButton', 'DashboardStatus'], link)
    imports += "import { connection, Connection } from '../client/Connection';\n"
    data = '''  @Local busy: boolean = false;
  @Local calls: number = 0;
  @Local conn: Connection = connection;

  private change(): void {
    this.conn.intent = this.conn.intent === 'started' ? 'stopped' : 'started';
    this.conn.forward = this.conn.intent === 'started' ? 'running' : 'stopped';
    this.conn.listenersOpen = this.conn.forward === 'running';
    this.conn.tunAttached = this.conn.listenersOpen;
  }
'''
    body = '''      Button('State ' + this.calls).id('calls-' + this.calls).height(40)
        .onClick((): void => { this.change(); this.busy = false; })
      Row({ space: 40 }) {
'''
    for prefix in ['Old', '']:
        body += f'''        {prefix}DashboardRunButton({{ interactive: !this.busy, available: true, visible: true,
          busy: this.busy, onToggle: (): void => {{ this.busy = true; this.calls++; }} }})
'''
    body += '''      }.height(112)
      Button('Decorations').id('decorations').height(40).onClick((): void => this.change())
      Stack() { OldDashboardStatus() }.width(336).height(208)
      Stack() { DashboardStatus() }.width(336).height(208)
'''
    mount(ets, imports, data, body)


def check_run():
    head = locate('decorations')[3]
    def controls():
        return sorted((r, e) for r, _, e in buttons() if r[2] - r[0] == 308 and r[1] < head)

    active = controls()
    assert [e for _, e in active] == [True, True], active
    still = image()
    press(active[1][0])
    locate('calls-1')
    assert [e for _, e in controls()] == [False, False]
    for rect, _ in active:
        press(rect)
    locate('calls-1')
    busy = image()
    # 在圆形按钮左侧的实色区域取样，不比较旋转进度图标本身。
    def contrast(frame, rect):
        x, y = rect[:2]
        return 255 - median(frame[p] for p in positions(x + 70, y + 110, x + 95, y + 185))
    values = [(contrast(still, r), contrast(busy, r)) for r, _ in active]
    print('Run appearance', values, flush=True)
    assert values[0][0] > 50 and values[1][0] > 50
    assert values[0][1] < values[0][0] * 0.7 and abs(values[1][1] - values[1][0]) < 5
    click('calls-1')
    assert [e for _, e in controls()] == [True, True]
    running = image()
    click('decorations')
    idle = image()
    # 同一块卡片上缘，右上角的装饰与其下的启停按钮分开比对。
    for offset in (0, 728):
        rect = (689, head + offset + 88, 1170, head + offset + 214)
        # 两个历史色值 #E9E5EC、#D9E5FF 的红通道只差 16，取大于量化噪声的色差。
        drift, backwards = [sum(abs(still[p] - f[p]) > 10 for p in positions(*rect, 2)) for f in (running, idle)]
        print('Decoration', offset, drift, backwards, flush=True)
        assert backwards < 100 and (drift > 500) == bool(offset)


def mask(ets):
    imports = home(ets, 'bc0869b1', ['DashboardMask'])
    imports += "import { appAppearance, AppearanceState } from '../components/AppearanceState';\n"
    mount(ets, imports, '''  @Local on: boolean = true;
  @Local style: AppearanceState = appAppearance;
''', '''      Button('Power').id('power').height(40).onClick((): void => { this.on = !this.on; })
      Stack() { OldDashboardMask({ power: this.on ? 'on' : 'off' }) }.height(160)
      Stack() { DashboardMask({ power: this.on ? 'on' : 'off' }) }.height(160)
      Button('Theme').id('theme').height(40).onClick((): void => { this.style.dark = !this.style.dark; })
''')


def check_mask():
    top = locate('power')[3]
    def sharpness(frame, y):
        # 大半径模糊会削去白笔触的陡峭边缘。逐列取中心笔触的最大相邻行亮度差。
        stride = WIDTH * 3
        peaks = []
        for x in range(523, 795, 3):
            edges = [abs(frame[p] - frame[p + stride]) for p in positions(x, y + 199, x + 1, y + 352)]
            peaks.append(max(edges))
        return median(peaks)
    themes = []
    for theme in ('light', 'dark'):
        connected = image()
        click('power')
        off = image()
        click('power')
        again = image()
        scores = [[sharpness(f, top + dy) for dy in (0, 560)] for f in (connected, off, again)]
        print('Mask', theme, scores, flush=True)
        for old, fixed in [scores[0], scores[2]]:
            assert fixed > 20 and fixed > 2 * old, (theme, scores)
        assert max(scores[1]) < scores[0][1] / 2
        themes.append(connected)
        if theme == 'light':
            click('theme')
    assert region_delta(*themes, (270, top + 710, 1070, top + 855)) > 3000


def block(text, start, indent=''):
    begin = text.index(start)
    end = text.index('\n' + indent + '}', begin)
    return text[begin:end + len(indent) + 2]


def readings(ets):
    imports = '''import { appAppearance, AppearanceState } from '../components/AppearanceState';
import { uiResourceText } from '../components/ResourceText';
import { HEADER_ICON_SIZE, HEADER_ACTION } from '../components/Theme';
'''
    labels = source('ed809c59', 'components/Labels')
    data = '''  @Local sample: string = '1';
  @Local available: boolean = false;
  @Local calls: number = 0;
  @Local private appStyle: AppearanceState = appAppearance;
'''
    rows = ['', '']
    for kind in ['LabeledValue', 'LegendItem']:
        imports += block(labels, '@ComponentV2\nexport struct ' + kind) + '\n'
        # ed809c59 父版没有这两张新卡，只恢复提交说明中的多参数按值传递，不改绘制主体。
        data += f'''  @Builder
  Prior{kind}(label: string, value: string) {{
    {kind}({{ label: label, value: value }})
  }}
'''
        rows[0] += f"        Stack() {{ this.Prior{kind}('N', this.sample) }}.width(152)\n"
        rows[1] += f"        Stack() {{ {kind}({{ label: 'N', value: this.sample }}) }}.width(152)\n"
    body = '''      Button('Read').id('read').height(40).onClick((): void => {
        this.sample = this.sample === '1' ? '8888888888' : '1';
      })
'''
    for row in rows:
        body += '      Row() {\n' + row + '      }.height(64)\n'
    body += '''      Button('Toggle').id('toggle').height(40).onClick((): void => { this.available = !this.available; })
'''
    rows = ['', '']
    for page, method, component in [('tools/AddedRulesPage', 'HeaderAction', 'AddedRuleHeaderButton'),
                                     ('tools/ProxyFiltersPage', 'HeaderButton', 'ProxyFilterHeaderButton'),
                                     ('profiles/LocalProxiesPage', 'HeaderButton', 'LocalProxyHeaderButton'),
                                     ('profiles/CustomProfileEditor', 'IconAction', None)]:
        older = source('54752b1b^', 'features/' + page)
        newer = source('54752b1b', 'features/' + page)
        name = 'Old' + page.split('/')[-1]
        prior = block(older, '  @Builder\n  ' + method + '(', '  ')
        data += prior.replace(method + '(', name + '(', 1) + '\n'
        rows[0] += f'''        this.{name}($r('sys.symbol.plus'), $r('app.string.action_add'), this.available,
          (): void => {{ this.calls++; }})
'''
        if component:
            imports += block(newer, '@ComponentV2\nstruct ' + component) + '\n'
            call, event = component, 'onPress'
        else:
            imports += block(newer, 'interface CustomProfileIconAction') + '\n'
            data += block(newer, '  @Builder\n  IconAction(', '  ') + '\n'
            call, event = 'this.IconAction', 'invoke'
        rows[1] += f'''        {call}({{ icon: $r('sys.symbol.plus'), label: $r('app.string.action_add'),
          available: this.available, {event}: (): void => {{ this.calls++; }} }})
'''
    for row in rows:
        body += '      Row({ space: 20 }) {\n' + row + '      }.height(64)\n'
    body += "      Button('Clicks ' + this.calls).id('count-' + this.calls).height(40)\n"
    mount(ets, imports, data, body)


def check_readings():
    top = locate('read')[3]
    initial = image()
    click('read')
    changed = image()
    click('read')
    back = image()
    for x in (128, 660):
        for dy in (0, 224):
            box = (x, top + dy, x + 532, top + dy + 224)
            diff, restored = region_delta(initial, changed, box), region_delta(initial, back, box)
            print('Live reading', x, dy, diff, restored, flush=True)
            assert restored < 12 and (diff > 180 if dy else diff < 12)
    row_top = locate('toggle')[3]
    count = 0
    for enabled in [False, True, False, True]:
        rows = buttons()
        for i in range(2):
            line = sorted((b, e) for b, _, e in rows if row_top + i * 224 <= b[1] < row_top + (i + 1) * 224)
            states = [e for _, e in line]
            print('Enabled', enabled, i, states, flush=True)
            assert states == [enabled and i == 1] * 4, line
            for rect, active in line:
                press(rect)
                count += int(active)
        locate(f'count-{count}')
        click('toggle')
