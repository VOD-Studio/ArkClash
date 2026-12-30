import assert from 'node:assert/strict';
import { test } from 'node:test';
import { loadComponent } from './arkui-controls.mjs';

const $r = id => ({ id });
const curves = { cubicBezierCurve: (...points) => points, springMotion: (...points) => points };
const ui = { curves, LengthMetrics: { vp: value => value }, UIUtils: { applySync: apply => apply() } };
const motion = loadComponent('Motion', {}, {}, { scope: ['INTERACTIVE_FRAME_RATE'] });
const design = {
  HdsBarStyle: { EXPAND: 'expand', COLLAPSE: 'collapse' },
  ScrollEffectType: { IMMERSIVE_GRADIENT_BLUR: 'gradient' },
  hdsMaterial: { MaterialType: { NONE: 'none', IMMERSIVE: 'immersive' }, MaterialLevel: { ADAPTIVE: 1, EXQUISITE: 2 } }
};
const theme = loadComponent('Theme', { '@kit.ArkUI': ui, '@kit.UIDesignKit': design }, { $r });
const transition = loadComponent('RowExpandTransition', { './Theme': theme }, {}, {});

function animations() {
  const endings = [];
  function animateTo(options, change) {
    change();
    if (options.onFinish) endings.push(options.onFinish);
  }
  return { animateTo, animateToImmediately: animateTo, endings };
}

function stack() {
  const routes = [];
  return {
    size: () => routes.length,
    getAllPathName: () => routes.map(route => route.name),
    pushPath: route => routes.push(route),
    popToIndex: i => routes.splice(i + 1),
    replacePath: route => routes.splice(-1, 1, route),
    pop: () => routes.pop()
  };
}

function navigation() {
  const insets = { wide: true, widthVp: 900 };
  const destination = loadComponent('ScrollDestination', {
    './WindowInsets': { windowInsets: () => insets }, './AppearanceState': { appAppearance: {} },
    './RowExpandTransition': transition
  }, { NavPathStack: class {} }, {
    scope: ['emptyActions', 'DestinationSearchState', 'destinationSearch', 'ToolDetailStack', 'pendingToolRootRoute',
      'markPendingToolRoot'], classes: { ScrollDestination: true }
  });
  const { Index, MainTabShell } = loadComponent('../pages/Index', {
    '../components/ScrollDestination': destination, '../components/RowExpandTransition': transition,
    '../components/Theme': theme, '../features/tools/ToolRoutes': loadComponent('../features/tools/ToolRoutes'),
    '@kit.UIDesignKit': design
  }, { Curve: { EaseOut: 'out' } }, {
    scope: ['Tab', 'TRANSITION_HOST_ID', 'useTabRail'],
    classes: {
      MainTabShell: true,
      Index: ['layoutGeneration', 'previousLayout', 'layoutAlpha', 'captureLayout', 'clearLayout', 'openToolRoute',
        'syncToolsLayout', 'hideTabs', 'floatingBarStyle', 'onScrollDirection', 'rail', 'resetMiniBar']
    }
  });
  const shell = new MainTabShell();
  shell.setActive(3);
  const root = Object.assign(new Index(), {
    shell, insets, appStyle: { floating: true, runButton: true }, toolStack: stack(), stack: stack(),
    rowTransition: new transition.RowExpandController()
  });
  return { root, destination };
}

test('scroll ignores overscroll and jitter, restoring the mini bar at the top without another fling', () => {
  const { TabPage } = loadComponent('TabPage', {}, { ScrollSource: { EDGE_EFFECT: 'bounce' } }, {
    scope: ['DIRECTION_THRESHOLD'], classes: { TabPage: ['scrollDirection', 'down'] }
  });
  const { root } = navigation();
  root.insets.wide = false;
  const changes = [];
  root.tabs = { applyMiniBarStyle(style) {
    changes.push(style);
    root.floatingBarStyle.miniBar.onBarStyleChange(style);
  } };
  const tab = new TabPage();
  tab.onScrollDirection = down => root.onScrollDirection(down);
  for (const [position, delta, source] of [[0, 8, 'bounce'], [1, 1], [24, 23], [23, -1], [50, 27],
    [46, -4, 'bounce'], [0, -1], [0, 5, 'bounce'], [20, 20], [4, -16], [0, -4]]) {
    const before = changes.length;
    tab.scroller = { currentOffset: () => ({ yOffset: position }) };
    tab.scrollDirection(delta, source);
    if (source === 'bounce') assert.equal(changes.length, before, `回弹 ${delta} 不应提前改变底栏`);
  }
  assert.deepEqual(changes, ['expand', 'collapse', 'expand', 'collapse']);
  assert.equal(root.shell.miniBarExpanded, false);
  root.insets.wide = true;
  root.resetMiniBar();
  root.onScrollDirection(false);
  assert.equal(root.shell.miniBarExpanded, true);
  assert.equal(changes.length, 4);
});

test('split navigation hides back on the first frame only at the root, and respects unsaved edits', () => {
  const { root, destination } = navigation();
  const appear = pathStack => {
    const page = new destination.ScrollDestination();
    page.queryNavigationInfo = () => pathStack ? { pathStack } : undefined;
    page.aboutToAppear();
    return page;
  };
  root.toolStack = Object.assign(new destination.ToolDetailStack(), stack());
  root.openToolRoute('logs');
  const first = appear();
  assert.equal(first.hideBack(), true);
  first.aboutToDisappear();
  const ordinary = appear();
  assert.equal(ordinary.hideBack(), false);
  ordinary.aboutToDisappear();
  root.shell.toolSelection = 'logs';
  root.toolStack.pushPath({ name: 'edit' });
  const child = appear(root.toolStack);
  assert.equal(child.hideBack(), false);
  root.toolStack.guard = () => true;
  root.openToolRoute('network');
  assert.deepEqual(root.toolStack.getAllPathName(), ['logs', 'edit']);
  child.aboutToDisappear();
  root.toolStack.guard = () => false;
  root.openToolRoute('network');
  assert.deepEqual(root.toolStack.getAllPathName(), ['network']);
  const next = appear(root.toolStack);
  assert.equal(next.hideBack(), true);
  root.insets.wide = false;
  assert.equal(next.hideBack(), false);
  assert.equal(root.floatingBarStyle, undefined);
  next.aboutToDisappear();
  root.toolStack.pop();
  root.shell.toolSelection = '';
  root.openToolRoute('theme');
  assert.deepEqual(root.stack.getAllPathName(), ['theme']);
  assert.equal(root.toolStack.size(), 0);
  assert.ok(root.floatingBarStyle?.miniBar);
  root.stack.pop();
  assert.ok(root.floatingBarStyle?.miniBar);
  assert.equal(destination.destinationSearch.provided, false);
});

test('destination search clears a query before closing and returns title actions on exit', () => {
  const { destination } = navigation();
  const { HeaderSearch } = loadComponent('HeaderSearch', {
    './ScrollDestination': destination, './Theme': theme, './Motion': motion,
    './AppearanceState': { appAppearance: {} }, '@kit.ArkUI': ui
  }, {}, { classes: { HeaderSearch: true } });
  const dest = destination.destinationSearch;
  const field = new HeaderSearch();
  const actions = [];
  field.getUIContext = () => ({ getFocusController: () => ({ requestFocus: () => actions.push('focus') }) });
  field.onClose = () => { actions.push('close'); field.open = false; field.onOpenChanged(); };
  field.onQuery = text => { actions.push(text); field.query = text; field.onQueryChanged(); };
  field.open = true;
  field.clearLabel = 'clear';
  field.closeLabel = 'close';
  field.query = 'proxy';
  field.aboutToAppear();
  assert.equal(dest.active, false);
  dest.depth = 1;
  field.onOpenChanged();
  assert.ok(dest.active);
  assert.equal(dest.closeLabel, 'clear');
  dest.closeAction();
  assert.deepEqual(actions, ['', 'focus']);
  assert.ok(dest.active);
  assert.equal(dest.closeLabel, 'close');
  dest.closeAction();
  assert.deepEqual(actions, ['', 'focus', 'close']);
  assert.equal(dest.active, false);
  field.open = true;
  field.onOpenChanged();
  field.aboutToDisappear();
  assert.equal(dest.active, false);
});

test('search hands off the action slot without showing a miniature close button during the delay', () => {
  const scheduled = [];
  let actions;
  class Effect {
    static get OPACITY() { return Effect.opacity(0); }
    static opacity(alpha) { return new Effect({ alpha }); }
    static translate(shift) { return new Effect({ shift }); }
    static scale(scale) { return new Effect({ scale }); }
    static asymmetric(enter, exit) { actions = { enter, exit }; return actions; }
    constructor(values) { Object.assign(this, values); }
    combine(other) { return Object.assign(this, other); }
    animation({ delay = 0, duration }) {
      this.start = delay;
      this.end = delay + duration;
      scheduled.push(this);
      return this;
    }
  }
  loadComponent('ScrollDestination', { '@kit.ArkUI': ui }, {
    TransitionEffect: Effect, Curve: { EaseIn: 'in', Linear: 'linear' }
  }, { scope: ['SPLIT_OFFSET', 'SPLIT_IN', 'SPLIT_OUT', 'ACTIONS_TRANSITION'] });
  const opening = scheduled.find(effect => effect.shift);
  const closing = scheduled.find(effect => effect.scale && !effect.shift);
  assert.equal(opening.alpha, 0);
  assert.ok(opening.shift.x < 0 && opening.scale.x < 1);
  assert.ok(actions.exit.end <= opening.start, '更多按钮退场后才显示关闭键');
  assert.ok(closing.end <= actions.enter.start, '关闭键退场后才恢复操作栏');
});

test('tab preload preserves the live selection and refreshes the same content nodes on configuration change', async () => {
  const timers = new Map();
  const created = [];
  const refreshed = [];
  class ComponentContent {
    constructor(_, builder, args) { this.args = args; created.push(this); }
    updateConfiguration() { refreshed.push(this); }
  }
  const { MainTabShell, Index } = loadComponent('../pages/Index', {
    '@kit.ArkUI': { ComponentContent },
    '@kit.AccessibilityKit': { accessibility: { isAnimationReduceEnabledSync: () => false, onAnimationReduceStateChange() {} } },
    '../client/BackgroundKeep': { backgroundKeep: { setPipHost() {} } },
    '../client/BackupPreferences': {}, './Startup': { takeLibrary() {} }, './PipKeepHost': { PipKeepHost: class {} },
    '@kit.UIDesignKit': design, '../components/Motion': motion
  }, {
    $r, wrapBuilder: fn => fn,
    setTimeout: (task, delay) => { timers.set(task, delay); return task; }
  }, {
    scope: ['Tab', 'mainTabItem', 'PRELOAD_ORDER', 'STAGGER_PRELOAD_DELAY_MS', 'BACKUP_APPLY_DELAY_MS'],
    classes: {
      MainTabShell: true,
      Index: ['tabItems', 'aboutToAppear', 'preloadedTabs', 'preloadTimer', 'scheduleNextPreload', 'switchTab',
        'onScrollDirection', 'resetMiniBar', 'refreshTabConfiguration']
    }
  });
  const loaded = [];
  const root = Object.assign(new Index(), {
    shell: new MainTabShell(), insets: { wide: true }, appStyle: { motion: 'slide' },
    conn: { restore() {}, setDiagnosticsReceiverMounted() {} }, profiles: { load() {} }, syncProfiles() {},
    toolStack: { setInterception() {} }, getUIContext: () => ({ getUIObserver: () => ({ on() {} }) }),
    tabs: { async preloadItems(items) { loaded.push(...items); } }, scrollers: []
  });
  root.aboutToAppear();
  const initial = root.tabItems.slice();
  const selected = () => initial.filter(({ args }) => args.shell.isSelected(args.index)).map(({ args }) => args.icon);
  assert.deepEqual(selected(), ['dashboard']);
  root.scheduleNextPreload(1);
  const advance = async () => {
    const task = root.preloadTimer;
    assert.ok(timers.delete(task));
    task();
    await Promise.resolve();
  };
  await advance();
  root.switchTab(3);
  await advance();
  assert.deepEqual(loaded, [1, 2]);
  assert.deepEqual(selected(), ['tools']);
  root.refreshTabConfiguration();
  assert.equal(created.length, 4);
  assert.equal(refreshed.length, 4);
  for (const [index, item] of initial.entries()) {
    assert.equal(root.tabItems[index], item);
    assert.equal(refreshed[index], item);
  }
});

test('reversing a row transition releases the old proxy once and fences late end callbacks', () => {
  const { RowExpandController, destinationMask, rowCornerRadii, measureRowRect, isRectVisibleInHost } = transition;
  for (const density of [1, 1.5, 3]) {
    const host = { size: { width: 500, height: 800 }, windowOffset: { x: 171, y: 238 } };
    const row = { size: { width: 300, height: 48 }, windowOffset: { x: 185, y: 288 } };
    const context = { px2vp: n => n / density, getComponentUtils: () => ({ getRectangleById: id => id === 'row' ? row : host }) };
    const rect = measureRowRect(context, 'row', 'host', rowCornerRadii(0, 1, 16));
    assert.deepEqual([rect.x, rect.y, rect.topRadius, rect.bottomRadius], [14 / density, 50 / density, 16, 16]);
    for (const y of [-49, -48, -47, 0, 799, 800, 801]) {
      row.windowOffset.y = host.windowOffset.y + y;
      const shifted = measureRowRect(context, 'row', 'host', rowCornerRadii(0, 2, 16));
      assert.equal(isRectVisibleInHost(shifted), y > -48 && y < 800);
    }
    for (const released of [true, false]) {
      const control = new RowExpandController();
      const ended = [];
      const proxy = key => ({ finishTransition() { ended.push(key); control.onSystemEnd(key); } });
      const opening = control.beginOpen(rect, 'logs', proxy(control.token + 1));
      if (released) {
        control.releaseOpenProxy(opening);
        assert.deepEqual(ended, [opening]);
      }
      const closing = control.beginClose(rect, 'logs', proxy(control.token + 1));
      control.onSystemEnd(opening);
      control.complete(opening);
      control.releaseOpenProxy(opening);
      assert.ok(control.active && control.blockTouch);
      assert.deepEqual(ended, [opening]);
      control.complete(closing);
      control.complete(closing);
      assert.deepEqual(ended, [opening, closing]);
      assert.equal(control.active || control.blockTouch, false);
      assert.equal(destinationMask.hiddenRouteId, '');
    }
  }
});

test('breakpoint snapshots release late and superseded frames once, after unbinding', async () => {
  const { root } = navigation();
  const pending = [];
  const released = [];
  const frame = id => ({ async release() { released.push(id); } });
  const ui = animations();
  ui.getComponentSnapshot = () => ({ get: () => new Promise(resolve => pending.push(resolve)) });
  root.getUIContext = () => ui;
  root.shell.reduceMotion = false;
  root.captureLayout();
  root.captureLayout();
  const current = frame('current');
  pending[1](current);
  pending[0](frame('late'));
  await Promise.resolve();
  assert.equal(root.previousLayout, current);
  assert.deepEqual(released, ['late']);
  root.captureLayout();
  assert.equal(root.previousLayout, undefined);
  assert.deepEqual(released, ['late']);
  const newest = frame('new');
  pending[2](newest);
  await Promise.resolve();
  ui.endings[0]();
  assert.equal(root.previousLayout, newest);
  ui.endings[1]();
  assert.equal(root.previousLayout, undefined);
  root.shell.reduceMotion = true;
  root.captureLayout();
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.deepEqual(released, ['late', 'current', 'new']);
  assert.equal(pending.length, 3);
});

test('header and sheet geometry preserve first-row clearance with or without a drag bar', () => {
  const { ScrollSheet } = loadComponent('ScrollSheet', { './Theme': theme }, {}, {
    classes: { ScrollSheet: ['subheading', 'dragBar', 'headerHeight', 'topPadding', 'estimatedHeaderHeight'] }
  });
  const sheet = new ScrollSheet();
  for (const dragBar of [true, false]) {
    sheet.dragBar = dragBar;
    sheet.subheading = '';
    assert.equal(sheet.headerHeight(), theme.SHEET_HEADER_HEIGHT + 12);
    sheet.subheading = 'detail';
    assert.equal(sheet.headerHeight(), theme.SHEET_HEADER_HEIGHT + 11 + 12);
  }
});

test('immersive titles stay clear at rest and transition from zero on every glass setting', () => {
  for (const glass of ['none', 'standard', 'ultra']) {
    const style = theme.immersiveTitleStyle(glass);
    const effect = style.scrollEffectOpts;
    assert.equal(effect.enableScrollEffect, true);
    assert.equal(effect.scrollEffectType, 'gradient');
    assert.equal(effect.blurEffectiveStartOffset, 0);
    assert.equal(effect.blurEffectiveEndOffset, 24);
    assert.deepEqual(style.originalStyle.contentStyle, style.scrollEffectStyle.contentStyle);
    assert.deepEqual(style.systemMaterialEffect, theme.hdsGlass(glass));
  }
});

test('sheet title follows both live scrollers and drops old bindings when its content changes', () => {
  const { ScrollSheet } = loadComponent('ScrollSheet', { './Theme': theme }, {}, {
    classes: { ScrollSheet: ['boundScrollers'] }
  });
  const sheet = new ScrollSheet();
  const primary = { id: 'outer' };
  const secondary = { id: 'inner' };
  sheet.scroller = primary;
  assert.deepEqual(sheet.boundScrollers(), [primary]);
  sheet.secondaryScroller = secondary;
  assert.deepEqual(sheet.boundScrollers(), [primary, secondary]);
  sheet.scroller = undefined;
  assert.deepEqual(sheet.boundScrollers(), [secondary]);
  sheet.secondaryScroller = undefined;
  assert.deepEqual(sheet.boundScrollers(), []);
});

test('keyboard insets lift a short sheet by physical height plus gap, not by the navigation inset', () => {
  const { WindowInsets, sheetKeyboardBottom } = loadComponent('WindowInsets', { '@kit.ArkUI': ui });
  const insets = new WindowInsets();
  for (const density of [1, 1.5, 3, 4]) {
    const context = { px2vp: n => n / density };
    insets.bottom = 42 * density;
    for (const keyboard of [0, 240, 380, 1, 0]) {
      insets.keyboard = keyboard * density;
      assert.equal(sheetKeyboardBottom(context, insets), keyboard ? keyboard + 20 : 28);
      assert.equal(sheetKeyboardBottom(context, insets, 12, 6), keyboard ? keyboard + 6 : 12);
    }
  }
});
