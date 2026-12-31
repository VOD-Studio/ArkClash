"""保留真实 Navigation / HdsTabs / NavDestination，通过首个页签进入离线目标页。"""
import re
import subprocess
from statistics import median

from display import WIDTH, buttons, image, positions, ready, tap, ui
from screen_case import click, identified, locate, press, replace_once, source


def first_tab(page, controls):
    start = page.index('            DashboardTab({')
    end = page.index('\n          }\n          .tabBar(', start)
    return page[:start] + '''            Column({ space: 12 }) {
''' + controls + '''
            }.width('100%').height('100%').padding({ top: 132 })''' + page[end:]


def chooser(name, route):
    return f'''              Button('{name}').id('{name}').width(230).height(44)
                .onClick((): void => {{ this.stack.pushPath({{ name: {route} }}); }})
'''


def extra_routes(page, routes):
    mark = page.index('\n    if (name === ', page.index('  Routes(name:'))
    return page[:mark] + '\n' + routes + ' else ' + page[mark:].lstrip()


def resources(ets):
    # 两个根保留各自的导航安全区和页签尺寸；先回首页再销毁旧根。
    fixed = source('1f1f57bb', 'pages/Index')
    parent = source('1f1f57bb^', 'pages/Index')
    controls = chooser('geo', 'ToolRoute.Resources') + '''              Button('Root').id('change-root').onClick((): void => { this.previous = !this.previous; })
              Blank()
              Button('Edge').id('bottom').width(170).height(32)'''
    begin, end = '  build() {', '\n  @Builder\n  MiniBar()'
    def root(content, method):
        render = content[content.index(begin):content.index(end)]
        return first_tab(render, controls).replace(begin, '  @Builder\n  ' + method + '() {')
    replacement = '''  @Local previous: boolean = true;

  build() {
    if (this.previous) { this.Prior() } else { this.Fixed() }
  }

''' + root(parent, 'Prior') + '\n' + root(fixed, 'Fixed')
    (ets / 'pages/Index.ets').write_text(fixed[:fixed.index(begin)] + replacement + fixed[fixed.index(end):])


def top_buttons(rows):
    return sorted(r for r, _, _ in rows if r[0] > 640 and r[1] < 380 and 125 <= r[2] - r[0] <= 155)


def toolbar(count):
    return top_buttons(ready(lambda v: len(top_buttons(v)) >= count, '标题按钮', buttons))


def back(name):
    ui('keyEvent', 'Back')
    locate(name)


def check_resources():
    original = locate('bottom')
    def selected_tab():
        # 量首页选中图标和文字的纵向范围，避免只验证底层容器，而实际悬浮栏已经上移。
        frame = image()
        rows = [y for y in range(2270, 2744)
                if sum(frame[p + 2] - frame[p] > 110 for p in positions(95, y, 302, y + 1)) >= 9]
        assert len(rows) > 30, rows
        return min(rows), max(rows)
    tab = selected_tab()
    print('Resource root', original, tab, flush=True)
    click('geo')
    old = toolbar(2)
    print('Prior Geo', old, flush=True)
    assert all(0 < b[3] - b[1] < 20 for b in old), old
    back('geo')
    click('change-root')
    after = locate('bottom')
    assert after == original, (original, after)
    assert selected_tab() == tab
    click('geo')
    for i in range(2):
        actions = toolbar(2)
        print('Fixed Geo', actions, flush=True)
        assert all(137 <= b[3] - b[1] <= 142 and b[1] >= 136 for b in actions)
        left, top, right, bottom = actions[-1]
        # 离线刷新不可用；触摸“更多”的上下沿，必须真正弹出操作表。
        tap((left + right) // 2, (top + 7, bottom - 7)[i])
        ready(lambda v: any(r[1] > 1780 and r[2] - r[0] > 500 for r in v), '资源操作表')
        ui('keyEvent', 'Back')
        toolbar(2)
        back('geo')
        assert locate('bottom') == original
        assert selected_tab() == tab
        if i == 0:
            click('geo')


def diagnostics(ets):
    page = source('abcc6441', 'pages/Index')
    controls = routes = ''
    for name in ('Connections', 'Dns'):
        component = name + 'Page'
        path = 'features/tools/' + component
        old = replace_once(source('abcc6441^', path), "from './RecordFilters';", "from './PriorRecordFilters';")
        (ets / f'features/tools/Prior{component}.ets').write_text(old)
        page = f"import {{ {component} as Prior{component} }} from '../features/tools/Prior{component}';\n" + page
        alias = 'prior' + name
        routes += f"    if (name === '{alias}') {{ Prior{component}({{ foreground: this.foreground }}) }} else "
        controls += chooser(alias, "'" + alias + "'") + chooser(name, 'ToolRoute.' + name)
    (ets / 'features/tools/PriorRecordFilters.ets').write_text(source('abcc6441^', 'features/tools/RecordFilters'))
    (ets / 'pages/Index.ets').write_text(first_tab(extra_routes(page, routes.removesuffix(' else ')), controls))


def menu_rows(v):
    return sorted((r for r in v if r[2] - r[0] > 900 and r[3] - r[1] >= 194), key=lambda r: r[1])


def check_diagnostics():
    for name, count in [('Connections', 2), ('Dns', 4)]:
        click('prior' + name)
        previous = toolbar(2)[-1]
        print(name, 'prior', previous, flush=True)
        assert WIDTH - previous[2] < 50, previous
        back(name)
        click(name)
        left, top, right, bottom = toolbar(2)[-1]
        print(name, 'fixed', left, top, right, bottom, flush=True)
        assert WIDTH - right == 56 and right - left == 140 and 138 <= bottom - top <= 142
        x, y = (left + right) // 2, (top + bottom) // 2
        for i, point in enumerate([(x, top + 7), (x, bottom - 7), (left + 7, y), (right - 7, y)]):
            tap(*point)
            options = ready(lambda v: len(menu_rows(v)) == count, name + ' 菜单')
            rows = menu_rows(options)
            assert all(194 <= b[3] - b[1] <= 198 for b in rows), rows
            if i == 0 and name == 'Connections':
                # 选择“分组”进入四行二级菜单；不能残留上一级的两行。
                press(rows[-1])
                ready(lambda v: len(menu_rows(v)) == 4, '分组二级菜单')
                ui('keyEvent', 'Back')
            elif i == 1:
                tap(390, 850)
            elif i == 2:
                cancel, = [b for b in options if b[2] - b[0] > 900 and b[1] >= rows[-1][3] and b[3] - b[1] < 194]
                press(cancel)
            else:
                ui('keyEvent', 'Back')
            ready(lambda v: not menu_rows(v) and (left, top, right, bottom) in v, '退回诊断标题')
        back(name)


def spacing(rev, page):
    text = source(rev, 'features/tools/' + page)
    mark = {'LogsPage': '  LogControls() {', 'AddedRulesPage': '  FilterControls() {',
            'RecordFilters': 'export struct RecordFilterChips'}[page]
    return re.search(r'\.(?:padding|margin)\(\{ left: PAGE_GUTTER, right: PAGE_GUTTER, top: \d+[^}]*\}\)',
                     text[text.index(mark):])[0]


BARS = ('RecordFilters', 'LogsPage', 'AddedRulesPage')


def gutter(ets):
    # 当时的订阅模块从已退役的构建字段取版本号。仅为临时 entry 恢复同一份 go.mod 声明的值。
    manifest = subprocess.check_output(['git', 'show', '7d3fb38e:core/go.mod'], text=True)
    version = re.search(r'github\.com/metacubex/mihomo v(\S+)', manifest)[1]
    profile = ets.parents[2] / 'hvigorfile.ts'
    field = 'arkOptions.buildProfileFields = {'
    profile.write_text(replace_once(profile.read_text(), field, field + f"\n    MIHOMO_VERSION: '{version}',"))
    # 在同一标题栏下用可点的黑白标尺测边缘。间距修饰符原样取自三个历史控件。
    page = source('7d3fb38e', 'pages/Index')
    page = '''import { ScrollControls } from '../components/ScrollControls';
import { ScrollDestination } from '../components/ScrollDestination';
import { PAGE_GUTTER as TEST_GUTTER } from '../components/Theme';
''' + page
    controls = routes = cases = ''
    for i, bar in enumerate(BARS):
        for older in [True, False]:
            rev, name = ('7d3fb38e^', 'old') if older else ('7d3fb38e', 'new')
            key = name + str(i)
            attr = spacing(rev, bar).replace('PAGE_GUTTER', 'TEST_GUTTER')
            controls += chooser(key, "'" + key + "'")
            routes += f"    if (name === '{key}') {{ FilterSample({{ scene: '{key}' }}) }} else "
            cases += f"    if (this.scene === '{key}') {{ Row() {{ this.Ruler() }}{attr} }}\n"
    page = first_tab(extra_routes(page, routes.removesuffix(' else ')), controls)
    page += '''
@ComponentV2
struct FilterSample {
  @Param @Require scene: string;
  @Local hits: number = 0;

  @Builder
  Ruler() {
    Button({ type: ButtonType.Normal }) {
      Row() {
        ForEach([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16], (n: number) => {
          Column().width(2).height(32).backgroundColor(Color.Black).margin({ right: 2 })
        }, (n: number): string => n.toString())
        Text('Filter ' + this.hits).fontSize(15).fontColor(Color.Black)
      }
    }.width(196).height(32).padding(0).backgroundColor(Color.White).id('ruler-' + this.hits)
      .onClick((): void => { this.hits++; })
  }

  @Builder
  Heading() { Text('Records').fontSize(20) }

  @Builder
  Bar() {
''' + cases + '''  }

  build() {
    ScrollDestination({ heading: (): void => this.Heading() }) {
      ScrollControls({ controls: (): void => this.Bar() }) {
        Scroll() {
          Column() {
            Button('First').width(210).height(48).id('first')
            Column().width('100%').height(1200)
            Button('Last').width(210).height(48).id('last')
          }.width('100%')
        }.width('100%').height('100%')
      }
    }
  }
}
'''
    (ets / 'pages/Index.ets').write_text(page)


def contrast(frame, ruler):
    left, top, right, _ = ruler
    x = (left + right) // 2 - 120
    def row(y):
        stripe = [frame[p] for p in positions(x, y, x + 120, y + 1)]
        return max(stripe) - min(stripe)
    return [median(row(top + y + d) for d in range(4)) for y in (1, 12, 48)]


def check_gutter():
    for i, bar in enumerate(BARS):
        results = []
        for prefix in ('old', 'new'):
            name = prefix + str(i)
            click(name)
            marker = locate('ruler-0')
            item = locate('first')
            first = image()
            ui('swipe', 600, 2180, 600, 731, 1540)
            ready(lambda v: not identified('first', v) or identified('first', v) != item, '滚动正文', buttons)
            assert locate('ruler-0') == marker
            ui('swipe', 620, 676, 620, 2524, 2120)
            ready(lambda v: identified('first', v) == item, '回到原位置', buttons)
            assert locate('ruler-0') == marker
            restored = image()
            a, b = contrast(first, marker), contrast(restored, marker)
            print(bar, prefix, marker, a, b, flush=True)
            assert min(a[2], b[2]) > 190 and abs(a[0] - b[0]) < 35
            results.append((marker[1], min(a[0], b[0])))
            press(marker)
            locate('ruler-1')
            back(name)
        (old_y, old), (new_y, new) = results
        assert new_y > old_y and new > 190 and old < new - 25, (bar, results)
