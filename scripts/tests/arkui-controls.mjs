import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';

const ts = createRequire(import.meta.url)(process.env.ARKCLASH_TYPESCRIPT);

// 与配置页用例一样，只执行产品状态、事件和几何计算；不把声明式 build 当作宿主可渲染的组件。
function controls(file, source, { classes = {}, scope }) {
  const text = source.replace(/\bstruct(?=\s+\w+\s*\{)/g, 'class');
  const ast = ts.createSourceFile(file, text, ts.ScriptTarget.Latest, true, ts.ScriptKind.TS);
  const keep = [];
  for (const node of ast.statements) {
    if (ts.isImportDeclaration(node)) {
      keep.push(node.getText(ast));
      continue;
    }
    const name = ts.isVariableStatement(node) ? node.declarationList.declarations[0].name.getText(ast) : node.name?.text;
    if (ts.isClassDeclaration(node) && Object.hasOwn(classes, name)) {
      const members = [];
      for (const field of node.members) {
        const key = field.name?.getText(ast);
        if (!key || key === 'build' || (classes[name] !== true && !classes[name].includes(key))) continue;
        const decorators = ts.getDecorators(field) ?? [];
        if (decorators.some(d => d.expression.getText(ast) === 'Builder')) continue;
        members.push(text.slice(decorators.at(-1)?.end ?? field.getStart(ast), field.end));
      }
      keep.push(`export class ${name} {\n${members.join('\n')}\n}`);
    } else if (!scope || scope.includes(name)) {
      const decorators = ts.getDecorators(node) ?? [];
      if (decorators.some(d => ['ComponentV2', 'Component'].includes(d.expression.getText(ast)))) continue;
      if (decorators.some(d => d.expression.getText(ast) === 'Builder')) {
        if (ts.isFunctionDeclaration(node) && (!node.body.statements.length || scope?.includes(name))) {
          keep.push(text.slice(decorators.at(-1).end, node.end));
        }
        continue;
      }
      keep.push(node.getText(ast));
    }
  }
  return keep.join('\n');
}

export function loadComponent(file, imports = {}, globals = {}, selection) {
  const url = new URL(`../../entry/src/main/ets/components/${file}.ets`, import.meta.url);
  const source = readFileSync(url, 'utf8');
  const code = ts.transpileModule(selection ? controls(file, source, selection) : source, {
    compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS, experimentalDecorators: true }
  }).outputText;
  const exports = {};
  new Function('exports', 'require', 'ObservedV2', 'Trace', 'Computed', ...Object.keys(globals), code)(exports, name => {
    assert.ok(name in imports, `unexpected import ${file}: ${name}`);
    return imports[name];
  }, type => type, () => {}, () => {}, ...Object.values(globals));
  return exports;
}
