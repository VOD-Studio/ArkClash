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
