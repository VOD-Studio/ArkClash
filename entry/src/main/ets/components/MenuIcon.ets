import { util } from '@kit.ArkTS';
import { appAppearance } from './AppearanceState';
import { iconStyleOf, STICKER_EDGE, STICKER_INK } from './AppIcon';
import { BOLD_ICONS, BoldIconDef } from './BoldIconData';
import { symbolIconRule, SymbolIconRule } from './SymbolIcon';

const CACHE: Map<string, string> = new Map<string, string>();
const INK_LIGHT: string = '#182431';
const INK_DARK: string = '#F2F3F5';
// 与 resources/base 与 dark 的 status_error 保持一致，避免深浅色下图标与删除文案色差。
const DANGER_LIGHT: string = '#E5484D';
const DANGER_DARK: string = '#FF6B6B';
const ROUND_STROKE: string = 'stroke-linecap="round" stroke-linejoin="round"';

function layerSvg(kind: string, d: string, color: string, solid: boolean, base: number, fill: number, ring: number): string {
  const stroke = (width: number): string => `fill="none" stroke="${color}" stroke-width="${width}" ${ROUND_STROKE}`;
  switch (kind) {
    case 'dot': return `<path d="${d}" fill="${color}"/>`;
    case 'fill': return `<path d="${d}" fill="${color}" stroke="${color}" stroke-width="${fill}" stroke-linejoin="round"/>`;
    case 'ring':
    case 'thick': return `<path d="${d}" ${stroke(solid ? ring : base)}/>`;
    default: return `<path d="${d}" ${stroke(base)}/>`;
  }
}

function cutSvg(kind: string, d: string, fillStroke: number, cut: number): string {
  switch (kind) {
    case 'cutdot': return `<path d="${d}" fill="#000"/>`;
    case 'cutfill': return `<path d="${d}" fill="#000" stroke="#000" stroke-width="${fillStroke}" stroke-linejoin="round"/>`;
    case 'cutw': return `<path d="${d}" fill="none" stroke="#000" stroke-width="4.6" stroke-linecap="round"/>`;
    default: return `<path d="${d}" fill="none" stroke="#000" stroke-width="${cut}" stroke-linecap="round"/>`;
  }
}

function isStickerShape(kind: string): boolean {
  return kind === 'fill' || kind === 'ring' || kind === 'thick' || kind === 'stroke' || kind === 'cutfill' || kind === 'dot';
}

function stickerStroke(kind: string): number {
  return kind === 'thick' ? 2.2 : 1.9;
}

// 与 AppIcon.StickerBody 一致：外扩 viewBox 避免贴纸灰白边、旋转与投影被系统 24vp 图标框裁切。
function buildStickerSvg(def: BoldIconDef): string {
  const shapes = def.f.filter((layer: string[]): boolean => isStickerShape(layer[0]));
  const shapePath = shapes.map((layer: string[]): string => layer[1]).join(' ');
  // 合并外形路径画投影，避免多路径图标在重叠处叠出深色斑块，且不依赖 SVG filter。
  const shadow = shapePath === '' ? '' :
    `<g transform="translate(0 1.5) rotate(${def.rot} 12 12)">` +
    `<path d="${shapePath}" fill="#141E3C" stroke="#141E3C" stroke-width="8.2" ${ROUND_STROKE} opacity="0.09"/>` +
    `<path d="${shapePath}" fill="#141E3C" stroke="#141E3C" stroke-width="6.8" ${ROUND_STROKE} opacity="0.16"/>` +
    `</g>`;
  const edge = shapes.map((layer: string[]): string =>
    `<path d="${layer[1]}" fill="${STICKER_EDGE}" stroke="${STICKER_EDGE}" stroke-width="6.6" ${ROUND_STROKE}/>`).join('');
  const white = shapes.map((layer: string[]): string =>
    `<path d="${layer[1]}" fill="#FFFFFF" stroke="#FFFFFF" stroke-width="5.2" ${ROUND_STROKE}/>`).join('');
  const base = def.f
    .filter((layer: string[]): boolean => layer[0] !== 'cut' && layer[0] !== 'cutdot' && layer[0] !== 'cutw')
    .map((layer: string[]): string => {
      const kind = layer[0];
      const fill = kind === 'cutfill' ? '#FFFFFF' : ((kind === 'fill' || kind === 'ring') ? def.sh : 'none');
      return `<path d="${layer[1]}" fill="${fill}" stroke="${STICKER_INK}" stroke-width="${stickerStroke(kind)}" ${ROUND_STROKE}/>`;
    }).join('');
  const fills = def.f.filter((layer: string[]): boolean => layer[0] === 'fill' || layer[0] === 'ring');
  let defs = '';
  let tint = '';
  if (fills.length > 0) {
    const maskPaths = fills.map((layer: string[]): string =>
      `<path d="${layer[1]}" fill="#fff" stroke="#fff" stroke-width="1.9" ${ROUND_STROKE}/>`).join('');
    defs = `<defs><mask id="c" maskUnits="userSpaceOnUse" x="-4" y="-4" width="32" height="32">` +
      `<rect x="-4" y="-4" width="32" height="32" fill="#000"/>${maskPaths}</mask></defs>`;
    const shiftPaths = fills.map((layer: string[]): string =>
      `<path d="${layer[1]}" fill="${def.c}"/>`).join('');
    tint = `<g mask="url(#c)"><g transform="translate(-1.3 -1.3)">${shiftPaths}</g></g>`;
  }
  const outline = def.f.map((layer: string[]): string => {
    const kind = layer[0];
    const fill = kind === 'cutdot' ? STICKER_INK : (kind === 'cutfill' ? '#FFFFFF' : 'none');
    const stroke = kind === 'dot' || kind === 'cutdot' ? 'none' : STICKER_INK;
    if (fill === 'none' && stroke === 'none') { return ''; }
    return `<path d="${layer[1]}" fill="${fill}" stroke="${stroke}" stroke-width="${stickerStroke(kind)}" ${ROUND_STROKE}/>`;
  }).join('');
  return `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="-3 -3 30 30">` +
    `${defs}${shadow}<g transform="rotate(${def.rot} 12 12)">${edge}${white}${base}${tint}${outline}</g></svg>`;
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
    .map((layer: string[]): string => layerSvg(layer[0], layer[1], ink, solid, style.base, style.fillStroke, style.ring)).join('');
  const cuts = layers.filter((layer: string[]): boolean => layer[0].startsWith('cut'));
  let inner = body;
  if (cuts.length > 0) {
    defs += `<mask id="m"><rect width="24" height="24" fill="#fff"/>${cuts.map((layer: string[]): string =>
      cutSvg(layer[0], layer[1], style.fillStroke, style.cut)).join('')}</mask>`;
    inner = `<g mask="url(#m)">${body}</g>`;
  }
  return `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24"><defs>${defs}</defs>${inner}</svg>`;
}

export function menuIconSvg(def: BoldIconDef, set: string, solid: boolean, dark: boolean, danger: boolean): string {
  if (set === 'sticker') {
    return buildStickerSvg(def);
  }
  const color = danger ? (dark ? DANGER_DARK : DANGER_LIGHT) : (dark ? INK_DARK : INK_LIGHT);
  return buildSvg(def, set, solid, color);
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
  const dark = appAppearance.isDark;
  const key = set === 'sticker' ? `sticker:${rule.key}` : `${set}:${rule.key}:${solid}:${dark}:${danger}`;
  const hit = CACHE.get(key);
  if (hit !== undefined) { return hit; }
  const uri = dataUri(menuIconSvg(def, set, solid, dark, danger));
  CACHE.set(key, uri);
  return uri;
}
