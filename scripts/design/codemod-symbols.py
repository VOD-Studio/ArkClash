#!/usr/bin/env python3
"""把 SymbolGlyph(x).fontSize(n).fontColor([c]) 改成 SymbolIcon({ symbol: x, iconSize: n, iconColor: c })。一次性迁移脚本。"""
import os, re, sys

DROP = {'fontWeight', 'renderingStrategy', 'symbolEffect', 'effectStrategy', 'fontSize', 'fontColor'}

def balanced(s, i):
    """s[i] 是 '('，返回匹配的 ')' 的下标。"""
    depth, q = 0, None
    j = i
    while j < len(s):
        c = s[j]
        if q:
            if c == '\\': j += 1
            elif c == q: q = None
        elif c in '\'"`': q = c
        elif c == '(': depth += 1
        elif c == ')':
            depth -= 1
            if depth == 0: return j
        j += 1
    raise ValueError('unbalanced')

def convert(src):
    out, i, n = [], 0, 0
    pat = re.compile(r'(?<![\w.])SymbolGlyph\(')
    while True:
        m = pat.search(src, i)
        if not m: out.append(src[i:]); break
        out.append(src[i:m.start()])
        start = m.end() - 1
        end = balanced(src, start)
        arg = src[start + 1:end].strip()
        pos = end + 1
        chain = []
        while True:
            m2 = re.compile(r'\s*\.(\w+)\(').match(src, pos)
            if not m2: break
            p = m2.end() - 1
            e = balanced(src, p)
            chain.append((m2.group(1), src[p + 1:e].strip()))
            pos = e + 1
        size = next((a for k, a in chain if k == 'fontSize'), None)
        color = next((a for k, a in chain if k == 'fontColor'), None)
        if color is not None:
            c = color.strip()
            if c.startswith('[') and c.endswith(']') and ',' not in re.sub(r'\([^()]*\)|\[[^\[\]]*\]', '', c[1:-1]):
                color = c[1:-1].strip()
            else:
                color = c + '[0]'
        props = [f'symbol: {arg}']
        if size is not None: props.append(f'iconSize: {size}')
        if color is not None: props.append(f'iconColor: {color}')
        indent = re.search(r'[ \t]*$', ''.join(out)).group(0)
        rest = [f'.{k}({a})' for k, a in chain if k not in DROP]
        text = 'SymbolIcon({ ' + ', '.join(props) + ' })'
        if rest: text += ''.join('\n' + indent + '  ' + r for r in rest)
        out.append(text)
        i = pos
        n += 1
    return ''.join(out), n

root = sys.argv[1]
total = 0
for dp, _, fs in os.walk(root):
    for f in fs:
        if not f.endswith('.ets') or f in ('SymbolIcon.ets', 'AppGlyph.ets', 'AppIcon.ets'): continue
        p = os.path.join(dp, f)
        s = open(p, encoding='utf-8').read()
        if 'SymbolGlyph(' not in s: continue
        new, n = convert(s)
        if n == 0: continue
        rel = os.path.relpath(os.path.join(root, 'components', 'SymbolIcon'), dp)
        if not rel.startswith('.'): rel = './' + rel
        imp = f"import {{ SymbolIcon }} from '{rel}';\n"
        lines = new.split('\n')
        last = max((k for k, l in enumerate(lines) if re.match(r"import .* from '.*';$|^\} from '.*';$", l)), default=-1)
        lines.insert(last + 1, imp.rstrip('\n'))
        open(p, 'w', encoding='utf-8').write('\n'.join(lines))
        total += n
        print(f, n)
print('total', total)
