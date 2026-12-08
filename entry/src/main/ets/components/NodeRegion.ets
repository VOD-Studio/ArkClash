import { i18n } from '@kit.LocalizationKit';

const NODE_FLAG: RegExp = new RegExp('\\p{Regional_Indicator}{2}', 'u');
const NODE_FLAG_GLOBAL: RegExp = new RegExp('\\p{Regional_Indicator}{2}', 'gu');
const REGIONAL_INDICATOR_A = 0x1F1E6;
// 鸿蒙中文系统字体不绘制台湾地区旗表情（显示为空白），仅在展示层替换为中国国旗，不改动原始节点名。
const TW_FLAG = '\uD83C\uDDF9\uD83C\uDDFC';
const CN_FLAG = '\uD83C\uDDE8\uD83C\uDDF3';

/** 规范化节点/代理组展示文本中的旗帜表情；按成对区域指示符匹配且保持 UTF-16 长度不变（不影响搜索高亮下标）。 */
export function displayNodeText(text: string): string {
  if (!text.includes(TW_FLAG)) {
    return text;
  }
  return text.replace(NODE_FLAG_GLOBAL, (flag: string): string => flag === TW_FLAG ? CN_FLAG : flag);
}

/** 从节点名里的国旗表情取两位地区码，没有国旗返回空串。 */
export function nodeRegionCode(name: string): string {
  const flag = NODE_FLAG.exec(name);
  if (flag === null) {
    return '';
  }
  let code = '';
  for (const symbol of flag[0]) {
    code += String.fromCharCode(65 + (symbol.codePointAt(0) ?? REGIONAL_INDICATOR_A) - REGIONAL_INDICATOR_A);
  }
  return code;
}

/** 节点名里国旗对应的地区名（按系统语言），认不出时返回空串。 */
export function nodeRegionName(name: string): string {
  const code = nodeRegionCode(name);
  if (code === '') {
    return '';
  }
  try {
    return i18n.System.getDisplayCountry(code, i18n.System.getSystemLocaleInstance().toString(), true);
  } catch (e) {
    return code;
  }
}

/** 节点名拆成名字和前缀标签：真实节点名多是「【1.5x】中转|台湾 HiNet」，倍率单独做成小标签，名字只留线路和地区。 */
export interface NodeNameParts {
  name: string;
  /** 前缀标签原文，如 1.5x；没有就是空串。 */
  tag: string;
  /** 标签是倍率时的数值；不是倍率为 0。 */
  multiplier: number;
}

const NODE_TAG: RegExp = new RegExp('^【([^】]+)】\\s*');

export function splitNodeTag(raw: string): NodeNameParts {
  const hit = NODE_TAG.exec(raw);
  if (hit === null) {
    return { name: raw, tag: '', multiplier: 0 };
  }
  const value = parseFloat(hit[1]);
  const isRate = /^\d+(\.\d+)?\s*[xX×]$/.test(hit[1].trim());
  return { name: raw.slice(hit[0].length), tag: hit[1].trim(), multiplier: isRate && Number.isFinite(value) ? value : 0 };
}
