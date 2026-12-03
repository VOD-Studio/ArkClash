const DASHBOARD_GROUP_LETTER: RegExp = new RegExp('[\\p{L}\\p{N}]', 'u');
const DASHBOARD_GROUP_EXTEND: string = '[\\p{Grapheme_Extend}\\p{Emoji_Modifier}\\p{Mc}]';
const DASHBOARD_GROUP_PICTURE: string = '\\p{Extended_Pictographic}' + DASHBOARD_GROUP_EXTEND +
  '*(?:\\u200D\\p{Extended_Pictographic}' + DASHBOARD_GROUP_EXTEND + '*)*';
const DASHBOARD_GROUP_GRAPHEME: RegExp = new RegExp('^(?:\\r\\n|\\p{Regional_Indicator}{2}|' +
  DASHBOARD_GROUP_PICTURE + '|[^\\p{Cc}\\p{Cf}])' + DASHBOARD_GROUP_EXTEND + '*(?:\\u200D)?|^[\\s\\S]', 'u');

export function dashboardGroupMonogram(name: string): string {
  const letter = DASHBOARD_GROUP_LETTER.exec(name);
  if (letter !== null) {
    return letter[0].toUpperCase();
  }
  return DASHBOARD_GROUP_GRAPHEME.exec(name)?.[0] ?? '';
}
