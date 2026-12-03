import { i18n } from '@kit.LocalizationKit';

const NODE_FLAG: RegExp = new RegExp('\\p{Regional_Indicator}{2}', 'u');
const REGIONAL_INDICATOR_A = 0x1F1E6;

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
