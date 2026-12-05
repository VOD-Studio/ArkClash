#!/usr/bin/env python3
"""从画布「全套 · 粗线圆润」导出的 FullBold.dc.html 生成 ArkTS 图标数据。
用法：gen-icons.py <FullBold.dc.html> <输出 .ets> [FullSticker.dc.html]
手绘贴纸每个图标有自己的颜色，从 FullSticker 里取（--c 主色、--sh 阴影色、旋转角）。"""
import re, sys

KEYS = """dashboard proxies profiles tools
search more close back forward expand collapse add remove join leave done selected unselected edit manage delete copy refresh sync undo redo sort filter drag show hide link unlink import download jump prefer textSize image scan input
speedtest locate connections exit group split merge switch start pause stop power run latency upload downloadSpeed speed localNode proxyFilter
memory traffic lan vpn network intranet serviceStatus expiry subscription verified encrypted
record logs theme advanced backup about addedRules ruleSets iconLibrary script folder
warning error success info""".split()

def f(v):
    s = ('%.2f' % float(v)).rstrip('0').rstrip('.')
    return s or '0'

def circle(cx, cy, r):
    return f'M{f(cx-r)} {f(cy)}a{f(r)} {f(r)} 0 1 0 {f(2*r)} 0a{f(r)} {f(r)} 0 1 0 {f(-2*r)} 0z'

def ellipse(cx, cy, rx, ry):
    return f'M{f(cx-rx)} {f(cy)}a{f(rx)} {f(ry)} 0 1 0 {f(2*rx)} 0a{f(rx)} {f(ry)} 0 1 0 {f(-2*rx)} 0z'

def rect(x, y, w, h, rx):
    r = min(rx, w / 2, h / 2)
    if r <= 0:
        return f'M{f(x)} {f(y)}h{f(w)}v{f(h)}h{f(-w)}z'
    return (f'M{f(x+r)} {f(y)}h{f(w-2*r)}a{f(r)} {f(r)} 0 0 1 {f(r)} {f(r)}v{f(h-2*r)}'
            f'a{f(r)} {f(r)} 0 0 1 {f(-r)} {f(r)}h{f(-(w-2*r))}a{f(r)} {f(r)} 0 0 1 {f(-r)} {f(-r)}'
            f'v{f(-(h-2*r))}a{f(r)} {f(r)} 0 0 1 {f(r)} {f(-r)}z')

def layers(svg):
    out = []
    for m in re.finditer(r'<(path|circle|rect|ellipse)\b([^>]*)>', svg):
        tag, raw = m.groups()
        a = dict(re.findall(r'([\w-]+)="([^"]*)"', raw))
        kind = a.get('class', 'stroke') or 'stroke'
        if tag == 'path': d = a['d']
        elif tag == 'circle': d = circle(float(a['cx']), float(a['cy']), float(a['r']))
        elif tag == 'ellipse': d = ellipse(float(a['cx']), float(a['cy']), float(a['rx']), float(a['ry']))
        else: d = rect(float(a['x']), float(a['y']), float(a['width']), float(a['height']), float(a.get('rx', 0)))
        out.append((kind, d))
    return out

def sticker_styles(path):
    out = []
    b = open(path, encoding='utf-8').read().split('<x-dc>')[1]
    for pair, _ in re.findall(r'<div class="cell"><div class="pair">(.*?)</div><small>([^<]*)</small></div>', b, re.S):
        m = re.search(r'<svg class="g F"[^>]*style="([^"]*)"', pair)
        st = m.group(1) if m else ''
        c = re.search(r'--c:(#[0-9A-Fa-f]{6})', st); sh = re.search(r'--sh:(#[0-9A-Fa-f]{6})', st)
        rot = re.search(r'rotate\((-?[\d.]+)deg\)', st)
        out.append((c.group(1) if c else '#C9D3E0', sh.group(1) if sh else '#9097A1', rot.group(1) if rot else '0'))
    return out

stickers = sticker_styles(sys.argv[3]) if len(sys.argv) > 3 else None
src = open(sys.argv[1], encoding='utf-8').read().split('<x-dc>')[1]
cells = re.findall(r'<div class="cell"><div class="pair">(.*?)</div><small>([^<]*)</small></div>', src, re.S)
assert len(cells) == len(KEYS) == 86, (len(cells), len(KEYS))
lines = ['// 由 scripts/design/gen-icons.py 从设计稿「全套 · 粗线圆润」生成，勿手改。',
         '// 每个图标两套图层：l 线性、f 实心；图层是 [类型, 路径] ，坐标系 24×24。', '',
         'export interface BoldIconDef {', '  label: string;', '  l: string[][];', '  f: string[][];', '  c: string;   // 手绘贴纸：主色', '  sh: string;  // 手绘贴纸：阴影色', '  rot: number; // 手绘贴纸：旋转角度', '}', '',
         'export const BOLD_ICONS: Record<string, BoldIconDef> = {']
for idx, (key, (pair, label)) in enumerate(zip(KEYS, cells)):
    sc, ssh, srot = stickers[idx] if stickers else ('#C9D3E0', '#9097A1', '0')
    l_svg, f_svg = re.findall(r'<svg class="g (?:L|F)".*?</svg>', pair, re.S)
    def enc(ls):
        return '[' + ', '.join("['%s', '%s']" % (k, d) for k, d in ls) + ']'
    lines.append(f"  '{key}': {{ label: '{label}', l: {enc(layers(l_svg))}, f: {enc(layers(f_svg))}, c: '{sc}', sh: '{ssh}', rot: {srot} }},")
lines.append('};')
open(sys.argv[2], 'w', encoding='utf-8').write('\n'.join(lines) + '\n')
print('ok', len(cells))
