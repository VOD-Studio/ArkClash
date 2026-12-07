import { common } from '@kit.AbilityKit';
import { ProxyDensity } from './ProxyLogic';
import { ProxyNodeRow } from './ProxyView';

// 网格里相邻两行节点卡的间距，也是卡片之间的横向间距。
export const PROXY_ROW_GAP = 8;
// 分组卡纵向间距，对齐配置页列表（listSpacing: 8）。
export const PROXY_GROUP_GAP = 8;
export const PROXY_GROUP_RADIUS = 24;

export function proxyTextScale(ui: UIContext): number {
  const context = ui.getHostContext() as common.UIAbilityContext;
  return ui.isFollowingSystemFontScale() ? Math.min(context.config.fontSizeScale ?? 1, ui.getMaxFontScale()) : 1;
}

// 分组列表按这里的高度计算懒加载位置，组件的实际排版必须与之一致。

/** 分组标题：默认字号下 64，对齐配置页卡片高度。 */
export function proxyHeaderHeight(scale: number): number {
  return 22 + 42 * scale;
}

/** 网格节点卡：默认字号下宽松 90、标准 78、紧凑 60。 */
export function proxyCardHeight(density: ProxyDensity, scale: number): number {
  if (density === 'compact') {
    return 26 + 34 * scale;
  }
  return (density === 'loose' ? 37 : 25) + 53 * scale;
}

/** 单列节点行：默认字号下宽松 72、标准 62（对齐首页节点抽屉）、紧凑 50。 */
export function proxyEntryHeight(density: ProxyDensity, scale: number): number {
  if (density === 'loose') {
    return 33 + 39 * scale;
  }
  if (density === 'compact') {
    return 15 + 35 * scale;
  }
  return 25 + 37 * scale;
}

/** 地区小标题：默认字号下 32。 */
export function proxyHeadingHeight(scale: number): number {
  return 14 + 18 * scale;
}

export function proxyBodyTop(columns: number): number {
  return columns === 1 ? 2 : 6;
}

export function proxyBodySide(columns: number): number {
  return columns === 1 ? 6 : 10;
}

function proxyBodyBottom(columns: number): number {
  return columns === 1 ? 10 : 12;
}

/** 展开分组里一行的总高，首末行带节点区的上下内边距。 */
export function proxyRowExtent(row: ProxyNodeRow, density: ProxyDensity, scale: number): number {
  const gap = row.columns === 1 ? 0 : PROXY_ROW_GAP;
  let extent = row.columns === 1 ? proxyEntryHeight(density, scale) : proxyCardHeight(density, scale) + gap;
  if (row.heading !== '') {
    extent += proxyHeadingHeight(scale);
  }
  if (row.first) {
    extent += proxyBodyTop(row.columns);
  }
  if (row.last) {
    extent += proxyBodyBottom(row.columns) - gap;
  }
  return extent;
}
