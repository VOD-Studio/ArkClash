import { util } from '@kit.ArkTS';
import { appAppearance } from './AppearanceState';
import { iconStyleOf } from './AppIcon';
import { BOLD_ICONS, BoldIconDef } from './BoldIconData';
import { symbolIconRule, SymbolIconRule } from './SymbolIcon';

const CACHE: Map<string, string> = new Map<string, string>();
const INK_LIGHT: string = '#182431';
const INK_DARK: string = '#F2F3F5';
const DANGER: string = '#D92D20';

function layerSvg(kind: string, d: string, color: string, solid: boolean, base: number, fill: number, ring: number, cut: number): string {
  const stroke = (width: number): string => `fill="none" stroke="${color}" stroke-width="${width}" stroke-linecap="round" stroke-linejoin="round"`;
  switch (kind) {
    case 'dot': return `<path d="${d}" fill="${color}"/>`;
    case 'fill': return `<path d="${d}" fill="${color}" stroke="${color}" stroke-width="${fill}" stroke-linejoin="round"/>`;
    case 'ring':
    case 'thick': return `<path d="${d}" ${stroke(solid ? ring : base)}/>`;
    default: return `<path d="${d}" ${stroke(base)}/>`;
  }
}

function cutSvg(kind: string, d: string, cut: number): string {
  switch (kind) {
    case 'cutdot': return `<path d="${d}" fill="#000"/>`;
    case 'cutfill': return `<path d="${d}" fill="#000" stroke="#000" stroke-width="${cut}" stroke-linejoin="round"/>`;
    case 'cutw': return `<path d="${d}" fill="none" stroke="#000" stroke-width="4.6" stroke-linecap="round"/>`;
    default: return `<path d="${d}" fill="none" stroke="#000" stroke-width="${cut}" stroke-linecap="round"/>`;
  }
}

function buildSvg(def: BoldIconDef, set: string, solid: boolean, color: string): string {
  const style = iconStyleOf(set);
  const layers = solid ? def.f : def.l.filter((layer: string[]): boolean => layer[0] !== 'cutw');
  const gradient = style.gradient;
  const ink = gradient === undefined ? color : 'url(#g)';
  let defs = '';
  if (gradient !== undefined) {
    const stops = gradient.map((c: string, i: number): string =>
      `<stop offset="${gradient.length === 1 ? 0 : i / (gradient.length - 1)}" stop-color="${c}"/>`).join('');
    defs += `<linearGradient id="g" gradientUnits="userSpaceOnUse" x1="3" y1="3" x2="21" y2="21">${stops}</linearGradient>`;
  }
  const body = layers.filter((layer: string[]): boolean => !layer[0].startsWith('cut'))
    .map((layer: string[]): string => layerSvg(layer[0], layer[1], ink, solid, style.base, style.fillStroke, style.ring, style.cut)).join('');
  const cuts = layers.filter((layer: string[]): boolean => layer[0].startsWith('cut'));
  let inner = body;
  if (cuts.length > 0) {
    defs += `<mask id="m"><rect width="24" height="24" fill="#fff"/>${cuts.map((layer: string[]): string =>
      cutSvg(layer[0], layer[1], style.cut)).join('')}</mask>`;
    inner = `<g mask="url(#m)">${body}</g>`;
  }
  return `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24"><defs>${defs}</defs>${inner}</svg>`;
}

function dataUri(svg: string): string {
  const bytes = new util.TextEncoder().encodeInto(svg);
  return 'data:image/svg+xml;base64,' + new util.Base64Helper().encodeToStringSync(bytes);
}

// 系统菜单项只收图片，不收自定义组件：把图标集里的图标画成 SVG 数据地址给 startIcon 用。
// 当前图标集里没有对应图标时返回空串，由调用方继续用系统符号。
export function menuIcon(symbol: Resource, danger: boolean = false): string {
  const rule: SymbolIconRule | undefined = symbolIconRule(symbol);
  if (rule === undefined) { return ''; }
  const def: BoldIconDef | undefined = BOLD_ICONS[rule.key];
  if (def === undefined) { return ''; }
  const set = appAppearance.config.iconSet;
  const style = iconStyleOf(set);
  const solid = rule.solid || style.filled;
  const color = danger ? DANGER : (appAppearance.isDark ? INK_DARK : INK_LIGHT);
  const key = `${set}:${rule.key}:${solid}:${color}`;
  const hit = CACHE.get(key);
  if (hit !== undefined) { return hit; }
  const uri = dataUri(buildSvg(def, set, solid, color));
  CACHE.set(key, uri);
  return uri;
}
