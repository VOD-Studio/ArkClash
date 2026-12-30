import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createRequire } from 'node:module';
import test from 'node:test';

export const ts = createRequire(import.meta.url)(process.env.ARKCLASH_TYPESCRIPT);
export const token = new Proxy({}, { get: (_, key) => key });
export const show = (rev, path) => execFileSync('git', ['show', `${rev}:entry/src/main/${path}`], { encoding: 'utf8' });

// 两侧都先执行相同输入；缺依赖、编译失败和未命中指定的差异均不计作反例。
export function comparisons(group, prepare = rev => rev) {
  return (id, sha, title, run, before, after) => {
    test(`${group}-${id} ${sha} ${title}`, async t => {
      const previous = await run(prepare(`${sha}^`));
      const fixed = await run(prepare(sha));
      assert.deepEqual(previous, before, `${sha}^ 未重现指定差异`);
      assert.deepEqual(fixed, after, `${sha} 未满足不变量`);
      assert.notDeepEqual(previous, fixed);
      t.diagnostic(`${sha}^ ${JSON.stringify(previous)} → ${JSON.stringify(fixed)}`);
    });
  };
}

// 与 scripts/tests/arkui-controls.mjs 一样，只装载指定的声明和成员，移除装饰器。
// 另把 ArkUI 的组件子块 Call(...) { ... } 降为 Call(...).children(() => { ... })，
// 保留条件、实参、属性链和回调原文。仅转换紧跟调用表达式的独立块；转换后须通过 TS 语法检查。
function memberText(ast, node) {
  const begin = ts.getDecorators(node)?.at(-1)?.end ?? node.getStart(ast);
  const insert = [];
  function visit(n) {
    if (ts.isBlock(n)) n.statements.forEach((block, index) => {
      const prev = n.statements[index - 1];
      if (prev && ts.isBlock(block) && ts.isExpressionStatement(prev) && ts.isCallExpression(prev.expression)) {
        insert.push([block.getStart(ast), '.children(() => '], [block.end, ')']);
      }
    });
    ts.forEachChild(n, visit);
  }
  if (node.body) visit(node.body);
  let source = ast.text.slice(begin, node.end);
  for (const [at, text] of insert.sort((a, b) => b[0] - a[0])) {
    source = source.slice(0, at - begin) + text + source.slice(at - begin);
  }
  return source;
}

export function loadView(rev, path, classes, scope, inputs, includeClasses = true) {
  const text = show(rev, `ets/${path}.ets`).replace(/\bstruct(?=\s+\w+\s*\{)/g, 'class')
    .replaceAll('$$this.', 'this.').replace(/(disabled:)\s*\{\s*\./g, '$1 () => { disabledStyle.');
  const ast = ts.createSourceFile(`${path}.ts`, text, ts.ScriptTarget.Latest, true, ts.ScriptKind.TS);
  const pieces = [];
  for (const decl of ast.statements) {
    const name = ts.isVariableStatement(decl) ? decl.declarationList.declarations[0].name.getText(ast) : decl.name?.text;
    if (ts.isClassDeclaration(decl) && Object.hasOwn(classes, name)) {
      const selection = classes[name];
      const body = typeof selection === 'function' ? [selection(decl.members.find(m => m.name?.text === 'build'))] :
        decl.members.filter(m => selection === true || selection.includes(ts.isConstructorDeclaration(m) ?
          'constructor' : m.name?.text)).map(m => memberText(ast, m));
      pieces.push(`export class ${name} {\n${body.join('\n')}\n}`);
    } else if (name && (includeClasses || !ts.isClassDeclaration(decl)) && (scope === true || scope.includes(name))) {
      pieces.push(memberText(ast, decl));
    }
  }
  const { outputText, diagnostics } = ts.transpileModule(pieces.join('\n'), { reportDiagnostics: true,
    compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS } });
  assert.deepEqual(diagnostics.map(d => d.messageText), [], `${rev} ${path} 转换失败`);
  const exports = {};
  new Function('exports', ...Object.keys(inputs), `(() => {${outputText}\n})();`)(exports, ...Object.values(inputs));
  return exports;
}

// 记录构建时的参数与父子关系；不模拟触摸分发、依赖追踪、插值、字形或系统合成。
export function viewTree(names) {
  const nodes = [];
  let parent;
  const ports = {};
  for (const name of names) ports[name] = (...args) => {
    const node = { name, arg: args[0], args, attrs: {}, parent, children: [] };
    parent?.children.push(node);
    nodes.push(node);
    const api = new Proxy({}, { get: (_, key) => (...values) => {
      if (key === 'children') {
        parent = node;
        try {
          if (name === 'ListItemGroup') node.arg?.header?.();
          values[0]();
        } finally { parent = node.parent; }
      } else if (key === 'attributeModifier') values[0].applyNormalAttribute(api);
      else node.attrs[key] = values.length === 1 ? values[0] : values;
      return api;
    } });
    return api;
  };
  const all = name => nodes.filter(n => n.name === name);
  return { ports, all, one(name, check = () => true) {
    const matches = all(name).filter(check);
    assert.equal(matches.length, 1, `${name} 目标不唯一`);
    return matches[0];
  }, draw(fn) { nodes.length = 0; fn(); return nodes[0]; } };
}
