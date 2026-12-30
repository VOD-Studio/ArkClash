import assert from 'node:assert/strict';
import { test } from 'node:test';
import { loadComponent } from './arkui-controls.mjs';

const ui = {
  LengthMetrics: { vp: value => value }, uiMaterial: { Material: { empty: 'none' } },
  curves: { cubicBezierCurve: (...p) => p, springMotion: (...p) => p }, UIUtils: { applySync: change => change() }
};
const effects = {
  Curve: { FastOutSlowIn: 'ease', EaseOut: 'easeOut', Linear: 'linear' },
  Color: { Transparent: 'transparent' }, BlurStyle: { NONE: 'off' },
  TransitionEffect: { IDENTITY: 'identity', scale: scale => ({ scale }) },
  Alignment: { Top: 'top', Bottom: 'bottom', TopStart: 'top-start', TopEnd: 'top-end',
    BottomStart: 'bottom-start', BottomEnd: 'bottom-end' },
  Placement: { BottomRight: 'bottom-right' }, HapticFeedbackMode: { ENABLED: 'on' }, MenuPreviewMode: { IMAGE: 'image' }
};
let now = 10000;
const header = loadComponent('HeaderMenu', { '@kit.ArkUI': ui, '@kit.AccessibilityKit': {} }, {
  ...effects, FontWeight: { Normal: 400 }, Date: { now: () => now }
}, {});

test('an anchor click during dismissal never reopens a menu, but a later tap works', () => {
  for (const close of ['toggle', 'close', 'markClosing']) {
    for (const delay of [0, 1, 319, 400]) {
      const menu = new header.MenuSwitch();
      menu.open();
      assert.ok(menu.shown);
      menu[close]();
      now += delay;
      menu.toggle();
      assert.equal(menu.shown, false);
      menu.markClosed();
      menu.open();
      assert.equal(menu.shown, false);
      now += 319;
      menu.toggle();
      assert.equal(menu.shown, false);
      now += 1;
      menu.open();
      assert.ok(menu.shown);
    }
  }
});

test('native menu anchors release their press before dismissal and respect reduced motion', () => {
  for (const create of [header.headerMenuOptions, header.valueMenuOptions]) {
    for (const motion of [false, true]) {
      let down = false;
      let dismissed = 0;
      const options = create(motion, {
        placement: 'above', targetSpace: 0, bare: true,
        onOpenChange: shown => { down = shown; }, onDisappear: () => { ++dismissed; }
      });
      options.onWillAppear();
      assert.ok(down);
      options.aboutToDisappear();
      assert.equal(down, false);
      assert.equal(dismissed, 0);
      options.onDisappear();
      assert.equal(dismissed, 1);
      assert.equal(options.placement, 'above');
      assert.equal(options.targetSpace, 0);
      assert.equal(options.transition, motion ? undefined : 'identity');
      assert.equal(options.backgroundColor, 'transparent');
      assert.equal(options.systemMaterial, 'none');
    }
  }
  const preview = header.contextMenuOptions(true, { placement: 'right', offset: { x: 5, y: 1 } }, 16);
  assert.equal(preview.transition, undefined);
  assert.equal(preview.placement, 'right');
  assert.deepEqual(preview.offset, { x: 5, y: 1 });
  assert.equal(preview.previewBorderRadius, 16);
  assert.equal(header.contextMenuOptions(false).previewAnimationOptions, undefined);
});

test('long-press preview keeps caller geometry but never scales the enclosing menu around its top edge', () => {
  const transition = effects.TransitionEffect.scale({ x: 0.45, y: 0.45, centerX: '50%', centerY: '0%' });
  for (const placement of ['left', 'right', 'above', 'below']) {
    const offset = { x: 8, y: -4 };
    const previewAnimationOptions = { scale: [0.98, 1.04] };
    const options = header.contextMenuOptions(true, { placement, offset, previewAnimationOptions, transition });
    assert.equal(options.transition, undefined);
    assert.deepEqual(options.previewAnimationOptions, previewAnimationOptions);
    assert.deepEqual(options.offset, offset);
    assert.equal(options.placement, placement);
  }
});

test('confirmation resolves once across duplicate taps, mask dismissal and failure to open', async () => {
  for (const motion of [true, false]) {
    const { showConfirmSheet } = loadComponent('ActionSheet', {
      '@kit.AccessibilityKit': { accessibility: { isAnimationReduceEnabledSync: () => !motion } },
      '@kit.ArkUI': { ComponentContent: class {
        constructor(_, builder, params) { this.params = params; }
        dispose() { this.disposed = true; }
      } }
    }, { ...effects, DialogAlignment: { Center: 'center' }, wrapBuilder: builder => builder },
    { scope: ['buildConfirmDialog', 'showConfirmSheet'] });
    for (const first of ['select', 'cancel', 'mask', 'error']) {
      const calls = [];
      let dialog, style;
      const prompt = {
        async openCustomDialog(content, options) {
          dialog = content;
          style = options;
          if (first === 'error') throw new Error('window closed');
        },
        async closeCustomDialog() { calls.push('close'); }
      };
      const action = { label: 'delete', action: () => calls.push('delete') };
      showConfirmSheet({ getPromptAction: () => prompt }, {
        actions: [action], onCancel: () => calls.push('cancel'), onDidDisappear: () => calls.push('gone')
      });
      assert.equal(style.transition, undefined);
      assert.equal(style.maskTransition, motion ? undefined : 'identity');
      assert.equal(style.dialogTransition, motion ? undefined : 'identity');
      if (first === 'error') {
        await Promise.resolve();
      } else {
        if (first !== 'mask') {
          if (first === 'cancel') dialog.params.onCancel();
          dialog.params.onSelect(action);
          dialog.params.onSelect(action);
          dialog.params.onCancel();
        }
        style.onDidDisappear();
      }
      assert.deepEqual(calls, first === 'select' ? ['delete', 'close', 'gone'] :
        first === 'cancel' ? ['cancel', 'close', 'gone'] : ['cancel', 'gone']);
      assert.ok(dialog.disposed);
    }
  }
});

const callbacks = new Map();
let nextTimer = 0;
const { TieredMenu } = loadComponent('TieredMenu', {
  './HeaderMenu': header, './WindowInsets': { windowInsets: () => ({ wide: false }) },
  './AppearanceState': { appAppearance: {} }, '@kit.ArkUI': ui, '@kit.AccessibilityKit': {}
}, {
  ...effects,
  setTimeout(task) { callbacks.set(++nextTimer, task); return nextTimer; },
  clearTimeout(id) { callbacks.delete(id); }
}, { classes: { TieredMenu: true } });

function menuFixture(wide, motion, sizes) {
  const menu = new TieredMenu();
  menu.motionEnabled = motion;
  menu.insets.wide = wide;
  const finishes = [];
  menu.getUIContext = () => ({ animateTo(options, apply) { apply(); if (options.onFinish) finishes.push(options.onFinish); } });
  menu.rows = sizes.map((n, i) => ({
    key: `group-${i}`, divider: i % 2 === 1, selected: '0',
    options: Array.from({ length: n }, (_, j) => ({ key: String(j), label: `Choice ${j}` }))
  }));
  return { menu, finishes };
}

test('nested menus stay inside the reserved surface above or below any trigger row', () => {
  for (const wide of [false, true]) {
    for (const alignBottom of [false, true]) {
      for (const sizes of [[1, 3, 7], [1], [8, 2], [1, 1, 1, 1, 2]]) {
        const { menu } = menuFixture(wide, false, sizes);
        menu.alignBottom = alignBottom;
        const height = menu.reservedHeight;
        const rowHeights = sizes.map((_, i) => 48 + (i % 2 ? 12 : 0));
        const primary = 12 + rowHeights.reduce((a, b) => a + b, 0);
        const tallest = Math.max(...sizes) * 48 + (wide ? 12 : 72);
        assert.equal(height, Math.max(primary, tallest), '向上展开不能给靠下的触发行额外预留透明尾部');
        let y = alignBottom ? height - primary : 0;
        assert.equal(menu.primaryOffset(), y);
        for (const [i, row] of menu.rows.entries()) {
          menu.tapRow(row);
          if (row.divider) y += 12;
          assert.equal(menu.rowTop(), y);
          assert.equal(menu.reservedHeight, height);
          const panel = menu.panelHeight();
          assert.equal(panel, sizes[i] * 48 + (wide ? 12 : 72));
          const top = menu.panelTop();
          assert.ok(top >= 0 && top + panel <= height, `wide=${wide}, above=${alignBottom}, row=${i}`);
          assert.equal(top, Math.min(y, height - panel));
          y += 48;
        }
        if (alignBottom) assert.equal(y + 12, height);
      }
    }
  }
});

test('submenu reserves a side lane on wide windows and returns to the trigger row on narrow windows', () => {
  for (const anchorEnd of [false, true]) {
    for (const alignBottom of [false, true]) {
      const { menu } = menuFixture(false, false, [2, 3]);
      menu.anchorEnd = anchorEnd;
      menu.alignBottom = alignBottom;
      const edge = alignBottom ? 'bottom' : 'top';
      menu.tapRow(menu.rows[1]);
      const stackedWidth = menu.reservedWidth;
      const stackedHeight = menu.panelHeight();
      assert.equal(menu.stackAlignment(), edge);
      menu.insets.wide = true;
      assert.equal(menu.stackAlignment(), `${edge}-${anchorEnd ? 'end' : 'start'}`);
      assert.ok(menu.reservedWidth > stackedWidth);
      assert.ok(menu.panelHeight() < stackedHeight);
      menu.insets.wide = false;
      assert.equal(menu.stackAlignment(), edge);
      assert.equal(menu.reservedWidth, stackedWidth);
      assert.equal(menu.current().key, menu.rows[1].key);
      menu.tapRow(menu.rows[1]);
      menu.rows = [{ key: 'action' }];
      assert.equal(menu.reservedWidth, menu.menuWidth);
    }
  }
});

test('late layout, fade and delayed selection never close or select a different submenu', () => {
  const { menu, finishes } = menuFixture(false, true, [2, 3]);
  const [a, b] = menu.rows;
  const picks = [];
  menu.onOption = (row, option) => picks.push([row, option]);
  menu.onClose = () => picks.push('close');
  menu.tapRow(a);
  assert.equal(menu.panelOpacity, 0);
  menu.tapOption(a, a.options[1]);
  assert.deepEqual(picks, []);
  menu.expandAfterLayout();
  assert.equal(menu.panelOpacity, 1);
  menu.tapRow(a);
  assert.ok(menu.showingOptions);
  assert.equal(menu.panelOpacity, 0);
  menu.tapRow(b);
  finishes.shift()();
  assert.equal(menu.current().key, b.key);
  menu.tapOption(a, a.options[1]);
  menu.tapOption(b, b.options[2]);
  assert.deepEqual(picks, [[b.key, '2']]);
  menu.rows = [a, { ...b, selected: '2' }];
  assert.equal(menu.current().selected, '2');
  const late = [...callbacks.values()].at(-1);
  menu.tapRow(a);
  late();
  assert.equal(menu.current().key, a.key);
  assert.equal(menu.lifted, true);
  menu.tapOption(a, a.options[0]);
  assert.equal(callbacks.size, 1);
  menu.aboutToDisappear();
  assert.equal(callbacks.size, 0);
});

test('tiered actions close before dispatch; choices and disabled rows do not close their host', () => {
  for (const wide of [false, true]) {
    for (const closeOnSelect of [true, false]) {
      const { menu } = menuFixture(wide, false, [2]);
      const row = menu.rows[0];
      row.closeOnSelect = closeOnSelect;
      const calls = [];
      menu.onClose = () => calls.push('close');
      menu.onOption = (_, key) => calls.push(key);
      menu.tapRow({ ...row, disabled: true });
      assert.equal(menu.showingOptions, false);
      menu.tapRow(row);
      menu.tapOption({ ...row, disabled: true }, row.options[0]);
      menu.tapOption(row, row.options[1]);
      assert.deepEqual(calls, closeOnSelect ? ['close', '1'] : ['1']);
      if (!closeOnSelect) assert.equal(menu.showingOptions, false);
    }
  }
});

test('press reaches all four corners, survives menu hold, and cancels after dragging or reuse', () => {
  const TouchType = { Down: 0, Move: 1, Up: 2, Cancel: 3 };
  const { PressRippleState } = loadComponent('PressRipple', {
    '@kit.ArkUI': ui, '@kit.AccessibilityKit': {}, './Motion': loadComponent('Motion', {}, {}, { scope: ['INTERACTIVE_FRAME_RATE'] })
  }, { ...effects, TouchType }, {});
  const animateTo = (_, apply) => apply();
  const context = { animateTo, animateToImmediately: animateTo };
  const ripple = new PressRippleState();
  for (const motion of [true, false]) {
    for (const [width, height] of [[40, 40], [328, 56], [744, 64], [62.5, 124.5]]) {
      ripple.resize(width, height);
      for (const x of [0, 1, width / 2, width - 1]) {
        for (const y of [0, height / 2, height - 1]) {
          const point = { x, y };
          const touch = (type, delta = 0, hold = false) => ripple.touch({
            type, changedTouches: [{ x: x + delta, y }], touches: type === TouchType.Up ? [] : [point]
          }, context, motion, hold);
          const lit = () => ripple.visible && ripple.inkOpacity > 0;
          touch(TouchType.Down);
          assert.ok(lit());
          assert.equal(ripple.flat, !motion);
          if (motion) {
            const radius = ripple.inkScale * ripple.diameter / 2;
            for (const cx of [0, width]) {
              for (const cy of [0, height]) assert.ok(Math.hypot(cx - x, cy - y) <= radius + 1e-6);
            }
          }
          touch(TouchType.Up, 0, true);
          assert.ok(lit());
          ripple.fadeOut(context);
          assert.equal(lit(), false);
          touch(TouchType.Down);
          touch(TouchType.Move, 8);
          assert.ok(lit());
          touch(TouchType.Move, 9);
          assert.equal(lit(), false);
          touch(TouchType.Down);
          touch(TouchType.Cancel);
          assert.equal(lit(), false);
          ripple.recycle();
          ripple.reset();
          assert.equal(ripple.visible, false);
        }
      }
    }
  }
});
