import assert from 'node:assert/strict';
import test from 'node:test';
import { execFileSync } from 'node:child_process';
import { createRequire } from 'node:module';

const ts = createRequire(import.meta.url)(process.env.ARKCLASH_TYPESCRIPT);
const locales = ['base', 'zh_CN'];
const cache = new Map();
function historical(rev, file) {
  const spec = `${rev}:entry/src/main/${file}`;
  if (!cache.has(spec)) cache.set(spec, execFileSync('git', ['show', spec], { encoding: 'utf8' }));
  return cache.get(spec);
}

// 仅观察历史代码实际提交的文本、参数及事件。没有 ArkUI 布局、依赖跟踪或像素模拟。
// 两侧跑完相同输入才检查观测值；编译、依赖、事件错误均直接失败。
function pair(number, sha, title, run, before, after) {
  test(`OldTools-${number} ${sha} ${title}`, async t => {
    const old = await run(`${sha}^`);
    const fixed = await run(sha);
    before(old);
    after(fixed);
    assert.notDeepEqual(old, fixed);
    t.diagnostic(`${sha}^ ${JSON.stringify(old)} → ${JSON.stringify(fixed)}`);
  });
}

// 只覆盖编译为数字 ID 的资源（params 不含资源名）。getStringSync(id) 无参数
// 取回原模板，Text(Resource) 消费格式参数。只支持本组用例用到的 %d、%s。
function language(rev, locale) {
  const { string } = JSON.parse(historical(rev, `resources/${locale}/element/string.json`));
  const ids = new Map(string.map(({ name }, index) => [`app.string.${name}`, index]));
  const $r = (key, ...args) => {
    if (!key.startsWith('app.string.')) return key;
    assert.ok(ids.has(key), `missing resource ${key}`);
    return { id: ids.get(key), params: args };
  };
  function getStringSync(id, ...args) {
    const template = string[id].value;
    if (!args.length) return template;
    let i = 0;
    const formatted = template.replace(/%[sd]/g, token => {
      const value = args[i++];
      if (token === '%d') assert.equal(typeof value, 'number');
      return String(value);
    });
    assert.equal(i, args.length);
    return formatted;
  }
  const text = value => typeof value === 'string' ? value : getStringSync(value.id, ...value.params);
  return { $r, text, getStringSync };
}

// 像 scripts/tests/arkui-controls.mjs 一样保留原方法，另投影指定控件的表达式和
// 所在条件分支。消除容器的 ArkUI 专用语法；样式不求值，不将宿主当作渲染器。
function parse(rev, file) {
  const source = historical(rev, `ets/${file}.ets`).replace(/\bstruct(?=\s+\w+\s*\{)/g, 'class')
    .replace(/\}\s*\.(?=\w+\()/g, '}; container.')
    .replace(/\{\s*\.(?=\w+\()/g, '{ style: container.');
  return ts.createSourceFile(file, source, ts.ScriptTarget.Latest, true, ts.ScriptKind.TS);
}
function compile(code, env) {
  const { outputText, diagnostics } = ts.transpileModule(code, { reportDiagnostics: true,
    compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS } });
  for (const diagnostic of diagnostics) throw Error(String(diagnostic.messageText));
  const exports = {};
  new Function('exports', ...Object.keys(env), outputText)(exports, ...Object.values(env));
  return exports;
}
function declarations(ast, names) {
  return ast.statements.filter(node => names.includes(ts.isVariableStatement(node) ?
    node.declarationList.declarations[0].name.text : node.name?.text)).map(node => node.getText()).join('\n');
}
function library(rev, file, names, env = {}) {
  return compile(declarations(parse(rev, file), names), env);
}
function project(node, controls) {
  if (ts.isBlock(node)) return node.statements.map(child => project(child, controls)).filter(Boolean).join('\n');
  if (ts.isIfStatement(node)) {
    const yes = project(node.thenStatement, controls);
    const no = node.elseStatement && project(node.elseStatement, controls);
    return yes || no ? `if (${node.expression.getText()}) {${yes}} ${no ? `else {${no}}` : ''}` : '';
  }
  if (!ts.isExpressionStatement(node)) return '';
  let call = node.expression;
  const modifiers = [];
  while (ts.isCallExpression(call) && ts.isPropertyAccessExpression(call.expression)) {
    const attr = call.expression;
    if (attr.expression.kind === ts.SyntaxKind.ThisKeyword) break;
    if (controls.includes(`.${attr.name.text}`)) {
      modifiers.unshift(`.${attr.name.text}(${call.arguments.map(a => a.getText()).join(',')})`);
    }
    call = attr.expression;
  }
  if (call.getText() === 'container' && modifiers.length) return `container${modifiers.join('')};`;
  if (!ts.isCallExpression(call)) return '';
  if (call.expression.getText() === 'ForEach') {
    const [list, callback] = call.arguments;
    if (!ts.isArrowFunction(callback)) return '';
    const body = project(callback.body, controls);
    return body ? `ForEach(${list.getText()}, (${callback.parameters.map(p => p.getText()).join(',')}) => { ${body} });` : '';
  }
  if (!controls.includes(call.expression.getText())) return '';
  return `${call.getText()}${modifiers.join('')};`;
}
function page(rev, file, name, fields, views, env, scope = []) {
  const ast = parse(rev, file);
  const klass = ast.statements.find(s => ts.isClassDeclaration(s) && s.name.text === name);
  const body = [];
  for (const member of klass.members) {
    const key = member.name?.text;
    if (Object.hasOwn(views, key)) {
      const view = views[key];
      if (typeof view === 'function') body.push(view(member.body));
      else body.push(`${key}() { ${project(member.body, view)} }`);
    } else if (fields.includes(key)) {
      const start = ts.getDecorators(member)?.at(-1)?.end ?? member.getStart();
      body.push(ast.text.slice(start, member.end));
    }
  }
  const code = `${declarations(ast, scope)}\nexport class ${name} {\n${body.join('\n')}\n}`;
  return compile(code, env)[name];
}

pair('001', '28b84d4c', '切换规则集行为和格式，回显与草稿一致', rev => locales.map(locale => {
  const { $r, text } = language(rev, locale);
  const inputs = [];
  function Select(options) {
    const input = {
      selected(i) { this.index = i; return this; },
      value(label) { this.label = text(label); return this; },
      onSelect(fn) { this.pick = fn; this.option = text(options[this.index].value); }
    };
    inputs.push(input);
    return input;
  }
  const Page = page(rev, 'features/tools/RuleSetsPage', 'RuleSetsPage',
    ['open', 'markChanged', 'behaviorIndex', 'formatIndex'],
    { FormFields: ['Select', '.selected', '.value', '.onSelect'] }, { Select, $r },
    ['RULE_SET_BEHAVIORS', 'RULE_SET_FORMATS', 'RULE_SET_BEHAVIOR_OPTIONS', 'RULE_SET_FORMAT_OPTIONS']);
  const p = new Page();
  const draft = { behavior: 'ipcidr', format: 'mrs', name: 'test', url: '' };
  p.open('options', draft);
  const labels = [];
  for (const [i, j, behavior, format] of [[2, 3, 'ipcidr', 'mrs'], [3, 1, 'classical', 'yaml'], [1, 2, 'domain', 'text'], [0, 0, 'auto', 'auto']]) {
    if (inputs.length) {
      inputs[0].pick(i); inputs[1].pick(j);
      assert.equal(p.dirty, true);
      inputs.length = 0;
    }
    p.FormFields();
    assert.deepEqual([p.behavior, p.format], [behavior, format]);
    assert.deepEqual(inputs.map(x => x.index), [i, j]);
    labels.push(inputs.every(x => x.label === x.option && x.option.length > 0));
  }
  p.open('options', draft);
  inputs.length = 0;
  p.FormFields();
  assert.deepEqual(inputs.map(x => x.index), [2, 3]);
  return [...labels, inputs.every(x => x.label === x.option)];
}), old => assert.ok(old.flat().every(x => !x)), fixed => assert.ok(fixed.flat().every(Boolean)));

pair('002', '25e40256', '连接及 DNS 状态与详情不常驻采集计数，失败仍能重试', rev => locales.map(locale => {
  const { $r, text } = language(rev, locale);
  const shown = [];
  let retry, retries = 0, detail, domain;
  const env = { $r, Text: value => shown.push(text(value)),
    Button: label => ({ onClick(fn) { assert.ok(text(label)); retry = fn; } }),
    DetailHeader: params => { domain = params.titleText; },
    ...library(rev, 'features/tools/RecordLabels', ['recordClock'], { $r }) };
  const Detail = page(rev, 'features/tools/RecordDetails', 'DnsRecordDetails',
    ['interruptions', 'evicted', 'dropped'], { build: ['Text', 'DetailHeader'] }, env);
  const counts = [];
  for (const name of ['ConnectionsPage', 'DnsPage']) {
    const Page = page(rev, `features/tools/${name}`, name, ['emptyTitle'],
      { StatusContent: ['Text', 'Button', '.onClick'], DetailSheet: ['DnsRecordDetails'] },
      { ...env, DnsRecordDetails: params => { detail = params; } });
    const p = new Page();
    p.store = { visibleRecords: 15, selected: { domain: 'example.test', time: '2026-12-05T12:00:00Z' },
      preferenceError: '', error: '', ready: true, streamState: 'live', retry() { retries++; } };
    for (const values of [[0, 0, 0], [41, 0, 0], [0, 52, 0], [0, 0, 63], [41, 52, 63]]) {
      [p.store.interruptions, p.store.dropped, p.store.evicted] = values;
      shown.length = 0;
      p.StatusContent();
      if (name === 'DnsPage') {
        p.DetailSheet();
        Object.assign(new Detail(), detail).build();
        assert.equal(domain, p.store.selected.domain);
      }
      if (shown.length) for (const message of shown) for (const value of values) assert.ok(message.includes(String(value)));
      counts.push(shown.length);
    }
    for (const [ready, state, key] of [[false, 'live', 'disconnected'], [true, 'retrying', 'connecting'], [true, 'failed', 'stream_failed']]) {
      Object.assign(p.store, { ready, streamState: state });
      shown.length = 0; retry = undefined;
      p.StatusContent();
      assert.equal(shown[0], text($r(`app.string.diagnostics_${key}`)));
      if (state === 'failed') retry(); else assert.equal(retry, undefined);
    }
  }
  assert.equal(retries, 2);
  return counts;
}), old => old.forEach(values => assert.deepEqual(values, [0,1,1,1,1,0,2,2,2,2])),
fixed => assert.ok(fixed.flat().every(n => n === 0)));

pair('003', '6d57d381', 'STUN 预设范围与生成的 UDP 端口规则相符', rev => locales.map(locale => {
  const { $r, text } = language(rev, locale);
  let id = 0;
  const rules = library(rev, 'client/AddedRules', ['addedRuleText', 'newAddedRule'], { newId: prefix => prefix + ++id });
  const file = 'features/tools/AddedRulePresets';
  const scope = ['AddedRulePreset', 'PRESETS'];
  const Presets = page(rev, file, 'AddedRulePresets', ['existing', 'selectedIds', 'toggle', 'confirm', 'pendingCount', 'freshRules'],
    {}, { $r, ...rules }, scope);
  const { presets } = compile(`${declarations(parse(rev, file), scope)}\nexport const presets = PRESETS;`, { $r, ...rules });
  const messages = [];
  const Card = page(rev, file, 'AddedRulePresetCard', [], { build: ['Text'] }, { $r, Text: value => messages.push(text(value)) });
  const preset = presets.find(item => item.id === 'stun');
  Object.assign(new Card(), { preset }).build();
  const p = new Presets();
  p.toggle(preset.id);
  assert.equal(p.pendingCount, 1);
  p.onAdd = rows => { p.existing = rows.map(row => rules.addedRuleText(row)); };
  p.confirm();
  assert.deepEqual(p.existing, ['AND,((NETWORK,UDP),(DST-PORT,3478/19302)),REJECT-DROP']);
  assert.equal(p.pendingCount, 0);
  const hint = messages.find(value => /WebRTC/i.test(value));
  assert.ok(hint && /IP/i.test(hint));
  return { limited: /STUN/i.test(hint) && /常用.*端口|common.*ports/i.test(hint),
    mitigation: /降低.*风险|减[轻少].*风险|reduce.*risk|mitigat/i.test(hint) };
}), old => assert.ok(old.every(x => !x.limited && !x.mitigation)),
fixed => assert.ok(fixed.every(x => x.limited && x.mitigation)));

pair('004', '91779cac', '数字资源 ID 的节点数、规则数与附加元信息', rev => locales.map(locale => {
  const { $r, text, getStringSync } = language(rev, locale);
  const labels = [];
  const Row = page(rev, 'features/resources/RuntimeProviderRow', 'RuntimeProviderRow',
    ['vehicleLabel', 'countText', 'ruleMetaText', 'updatedText'], { build: ['Text'] },
    { $r, Text: value => labels.push(text(value)), ...library(rev, 'components/ResourceText', ['uiResourceText']) });
  const row = new Row();
  row.getUIContext = () => ({ getHostContext: () => ({ resourceManager: { getStringSync } }) });
  const observations = [];
  for (const [kind, count, behavior, format] of [['proxy', 0, '', ''], ['proxy', 17, '', ''],
    ['rule', 381, 'domain', 'mrs'], ['rule', 92, '', 'yaml'], ['rule', 1, 'ipcidr', ''], ['rule', 0, '', '']]) {
    row.item = { name: 'same', kind, count, behavior, format, updatedAt: 0, error: '' };
    labels.length = 0;
    row.build();
    const label = labels.find(value => kind === 'proxy' ? /nodes|节点/.test(value) : /rules|规则/.test(value));
    assert.ok(label);
    const line = labels.join(' ');
    for (const part of [behavior, format].filter(Boolean)) assert.ok(line.includes(part));
    observations.push(label.match(/%d|\d+/)?.[0]);
  }
  return observations;
}), old => assert.ok(old.flat().every(x => x === '%d')),
fixed => fixed.forEach(values => assert.deepEqual(values, ['0','17','381','92','1','0'])));

pair('005', 'd281235b', '抓包导出与日志导出标题、脱敏范围、原文分发', rev => locales.map(locale => {
  const { $r, text } = language(rev, locale);
  let model;
  const Sheet = page(rev, 'components/ActionSheet', 'DiagnosticExportSheet', ['titleText', 'subtitleText'],
    { build: ['ObjectActionSheet'] }, { $r, ObjectActionSheet: props => { model = props; } });
  const env = { $r, DiagnosticExportSheet: props => Object.assign(new Sheet(), props).build() };
  const results = [];
  for (const [file, name, method, pending, shown] of [
    ['mitm', 'MitmCapturesPage', 'HarExportSheetBuilder', 'pendingHarRedact', 'harSheetShown'],
    ['tools', 'LogsPage', 'ExportSheetContent', 'pendingExportRedact', 'exportShown']]) {
    const Page = page(rev, `features/${file}/${name}`, name, [], { [method]: ['DiagnosticExportSheet'] }, env);
    const p = new Page();
    for (const redact of [true, false]) {
      p[shown] = true; p[pending] = !redact; model = undefined;
      p[method]();
      const choice = model.actions.find(item => (redact ? /脱敏|redact/i : /原文|original/i).test(text(item.label)));
      model.onAction(choice.key);
      assert.deepEqual([p[shown], p[pending]], [false, redact]);
    }
    const title = text(model.header.title), hint = text(model.header.subtitle);
    assert.match(hint, /脱敏|抹掉|redact/i);
    results.push([/HAR\s*1\.2/i.test(title), /请求头|headers/i.test(hint), /诊断|diagnostic/i.test(title), /链接|URLs/i.test(hint)]);
  }
  return results;
}), old => old.forEach(pair => pair.forEach(values => assert.deepEqual(values, [false,false,true,true]))),
fixed => fixed.forEach(pair => assert.deepEqual(pair, [[true,true,false,false],[false,false,true,true]])));

pair('006', '96531c52', '端云错误、首次备份、跨设备更新时间及主操作', rev => locales.map(locale => {
  const { $r, text } = language(rev, locale);
  const now = 1700000000000;
  const labels = [];
  const Page = page(rev, 'features/backup/BackupPage', 'BackupPage', ['cloudTitle','cloudErrorText','cloudSubtitle'],
    { CloudCard: ['Text'] }, { $r, Text: value => labels.push(text(value)), Date: { now: () => now },
      ...library(rev, 'components/Format', ['formatUpdatedAgo'], { $r }) });
  const p = new Page();
  function card(status, lastError, local = 0, remote = 0) {
    p.cloud = { status, lastError, lastSyncedAt: local, archiveUpdatedAt: remote, archiveExists: remote > 0 };
    labels.length = 0;
    p.CloudCard();
    return labels.slice(1);
  }
  const [empty, primary] = card('disabled', '');
  const enable = text($r('app.string.backup_cloud_enable'));
  const sync = text($r('app.string.backup_cloud_sync_now'));
  assert.notEqual(enable, sync);
  assert.deepEqual(card('disabled', 'switch_off'), [text($r('app.string.backup_cloud_err_switch_off')), enable]);
  assert.deepEqual(card('pending', 'network'), [text($r('app.string.backup_cloud_err_network')), sync]);
  const reasons = ['network','battery','server'].map(error => {
    const [reason, action] = card('disabled', error);
    return reason === text($r(`app.string.backup_cloud_err_${error}`)) && action === sync;
  });
  const minutes = [[13, 3], [4, 18], [0, 7]].map(([local, remote]) => {
    const [subtitle] = card('synced', '', local ? now - local * 60000 : 0, now - remote * 60000);
    return Number(subtitle.match(/\d+/)?.[0] ?? 0);
  });
  return { first: /未备份|not backed up/i.test(empty), sync: primary === sync, reasons, minutes };
}), old => old.forEach(row => assert.deepEqual(row, { first:false, sync:false, reasons:[false,false,false], minutes:[13,4,0] })),
fixed => fixed.forEach(row => assert.deepEqual(row, { first:true, sync:true, reasons:[true,true,true], minutes:[3,4,7] })));

pair('007', '96531c52', '端云注册回放不能吞掉本轮启动失败', async rev => {
  const SyncState = { COMPLETED: 1, STOPPED: 2, UPLOADING: 3, DOWNLOADING: 4 };
  const ErrorType = { NO_ERROR: 0 };
  const observations = [];
  for (const [state, code] of [[1,22400002],[2,22400001],[1,22400003],[0,0]]) {
    let started = false, listener;
    class FileSync {
      on(event, fn) {
        assert.equal(event, 'progress'); listener = fn;
        if (state) listener({ state, error: 0 });
      }
      off(event, fn) { assert.equal(fn, listener); listener = undefined; }
      async start() {
        started = true;
        if (code) throw Object.assign(new Error('synthetic'), { code });
        listener({ state: SyncState.UPLOADING, error: 0 });
        listener({ state: SyncState.COMPLETED, error: 0 });
      }
    }
    const timers = new Map();
    const Cloud = page(rev, 'client/CloudBackup', 'CloudBackupState', ['runFileSync'], {},
      { cloudSync: { SyncState, ErrorType, FileSync }, canIUse: () => true,
        setTimeout(fn, ms) { timers.set(ms, fn); return ms; }, clearTimeout(id) { timers.delete(id); },
        hilog: { info() {}, warn() {} } },
      ['DOMAIN','TAG','SYNC_WAIT_TIMEOUT_MS','NO_ACTIVITY_SETTLE_MS','ERR_CLOUD_NOT_READY','ERR_CLOUD_NO_NETWORK',
        'ERR_CLOUD_LOW_BATTERY','ERR_FS_PERM','ERR_FS_NOENT','ERR_FS_ACCES','mapCloudErrorType','mapStartExceptionCode']);
    const result = await new Cloud().runFileSync();
    assert.equal(started, true);
    assert.equal(listener, undefined);
    observations.push([result.completed, result.errorKey]);
  }
  return observations;
}, old => assert.deepEqual(old, [[true,''],[false,''],[true,''],[true,'']]),
fixed => assert.deepEqual(fixed, [[false,'network'],[false,'switch_off'],[false,'battery'],[true,'']]));

pair('008', '261fce72', '重写与本地映射编辑回显、初始列表定位及提交', rev => {
  const chips = [], lists = [];
  const Sheet = page(rev, 'features/mitm/MitmRewritesPage', 'MitmRuleEditorSheet',
    ['aboutToAppear','canSubmit','needsTarget','needsHeader','needsBodyReplace','submit','mlSource'],
    { build: ['ChoiceChip','List'] }, { $r: language(rev, 'base').$r, ForEach: (values, fn) => values.forEach(fn),
      ChoiceChip: params => chips.push(params), List: options => lists.push(options) },
    ['REWRITE_ACTIONS','STATUS_PRESETS','HEADER_OPS','CONTENT_TYPES']);
  const output = [];
  for (const value of ['reject-img','response-body','reject-200',500,404,200]) {
    const rewrite = typeof value === 'string';
    let saved;
    const existing = { id: 'test', tag: '', enabled: false, urlMatch: '^https://example.test', name: 'sample',
      ...rewrite ? { action: value, regex: 'a', replacement: 'b' } : { status: value, body: 'ok' } };
    const p = Object.assign(new Sheet(), { mode: rewrite ? 'rewrite' : 'mapLocal', reduceMotion: true,
      existingRewrite: rewrite ? existing : undefined, existingMapLocal: rewrite ? undefined : existing,
      onSaveRewrite: r => { saved = r; }, onSaveMapLocal: r => { saved = r; } });
    p.aboutToAppear();
    lists.length = chips.length = 0;
    p.build();
    const index = chips.findIndex(c => c.label === String(value) && c.selected);
    assert.ok(lists.length && chips.length);
    const start = lists[0].initialIndex ?? 0;
    output.push(index < 0 ? 'missing' : index - start);
    p.submit();
    assert.equal(saved.enabled, false);
    assert.equal(rewrite ? saved.action : saved.status, value);
    const alternate = chips.find(c => c.label === (rewrite ? 'reject' : '403'));
    alternate.onTap();
    p.submit();
    assert.equal(rewrite ? saved.action : saved.status, rewrite ? 'reject' : 403);
  }
  return output;
}, old => assert.deepEqual(old, ['missing',9,0,4,3,0]), fixed => assert.deepEqual(fixed, [1,1,0,1,1,0]));

pair('009', '9ddf9c13', '订阅详情只显示主机，主动复制保留完整地址', async rev => {
  const output = [];
  for (const locale of locales) {
    const { $r, text } = language(rev, locale);
    const labels = [], clipboard = [], clicks = [];
    const Profile = page(rev, 'features/profiles/ProfileDetails', 'ProfileDetails',
      ['titleText','copyLink','setCopied','toast','visible','copyTimer','copyTick','copied','expireMs'],
      { build: ['Text','this.Info','this.Hero'], Info: ['this.LinkRow'], Hero: ['Text'], LinkRow: ['Text','.onClick'] },
      { $r, Text: value => labels.push(text(value)), container: { onClick: fn => clicks.push(fn) },
        ...library(rev, 'shared/profiles/Download', ['hostOf'], { urlKit: { URL } }),
        pasteboard: { MIMETYPE_TEXT_PLAIN: 'text/plain', createData: (type, value) => ({ type, value }),
          getSystemPasteboard: () => ({ setData: async data => clipboard.push(data) }) } }, ['COPY_RESET_MS']);
    for (const [url, host] of [['https://sub.example.test/folder/list?ticket=synthetic#one','sub.example.test'],
      ['https://second.example.test:8443/a%20b?x=1&x=2#two','second.example.test']]) {
      labels.length = clicks.length = clipboard.length = 0;
      const p = Object.assign(new Profile(), { store: {}, item: { name: 'Sample', isSubscription: true, url, state: {} },
        reduceMotion: true, getUIContext: () => ({ getPromptAction: () => ({ showToast() {} }) }) });
      p.build();
      assert.equal(clipboard.length, 0);
      const leaked = labels.some(label => label.includes(url));
      const hostOnly = labels.includes(host) && !labels.some(label => /[?#]|:8443|%20/.test(label));
      if (clicks.length) {
        assert.equal(clicks.length, 1);
        clicks[0]();
        await Promise.resolve();
        clearTimeout(p.copyTimer);
        assert.deepEqual(clipboard, [{ type: 'text/plain', value: url }]);
      }
      output.push({ leaked, hostOnly, copied: clipboard.length });
    }
  }
  return output;
}, old => old.forEach(row => assert.deepEqual(row, { leaked:true, hostOnly:false, copied:0 })),
fixed => fixed.forEach(row => assert.deepEqual(row, { leaked:false, hostOnly:true, copied:1 })));

// 保留 Repeat 闭包的旧 ri.item，以相同名称提供新报告。直接执行字节标签表达式，
// 不预测运行时何时调度该表达式，也不模拟 Repeat 的自动刷新。
function byteLabel(method) {
  return body => {
    const expressions = [];
    function collect(node) {
      if (ts.isCallExpression(node) && node.expression.getText() === 'formatBytes') {
        let parent = node.parent;
        while (parent && !(ts.isCallExpression(parent) && parent.expression.getText() === 'Text')) parent = parent.parent;
        if (parent && ts.findAncestor(parent, ts.isArrowFunction)) expressions.push(parent.arguments[0].getText());
      }
      ts.forEachChild(node, collect);
    }
    collect(body);
    assert.equal(expressions.length, 1);
    return `${method}(ri) { return ${expressions[0]}; }`;
  };
}
pair('010', 'c10566e7', '同名排行旧行使用新报告的出口和域名字节及占比', rev => {
  const Page = page(rev, 'features/tools/TrafficStatsPage', 'TrafficStatsPage',
    ['activeReport','outboundBytesByName','domainBytesByName','outboundShareBase','outboundShareLabel'],
    { OutboundSection: byteLabel('outbound'), DomainSection: byteLabel('domain') },
    library(rev, 'components/Format', ['UNITS','formatBytes']), ['TRAFFIC_RANGES']);
  const outbound = { item: { name:'edge', upload:2, download:8 } };
  const domain = { item: { name:'sample.test', upload:4, download:7 } };
  const reports = new Map([['today', { total: 20, outbounds: [outbound.item], domains: [domain.item] }],
    ['week', { total: 800, outbounds: [{ name:'edge', upload:120, download:280 }], domains: [{ name:'sample.test', upload:30, download:60 }] }]]);
  const p = Object.assign(new Page(), { rangeIndex: 0, usage: { revision: 1, report: range => reports.get(range) } });
  const read = () => [p.outbound(outbound), p.domain(domain)];
  const values = [read()];
  reports.set('today', { total: 100, outbounds: [{ name:'edge', upload:55, download:20 }], domains: [{ name:'sample.test', upload:7, download:30 }] });
  p.usage.revision++;
  values.push(read());
  p.rangeIndex = 1;
  values.push(read());
  return values;
}, old => old.forEach(values => assert.deepEqual(values, ['10 B','11 B'])),
fixed => assert.deepEqual(fixed, [['10 B · 50%','11 B'],['75 B · 75%','37 B'],['400 B · 50%','90 B']]));
