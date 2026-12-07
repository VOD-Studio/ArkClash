const MONOGRAM_LETTER: RegExp = new RegExp('[\\p{L}\\p{N}]', 'u');
const MONOGRAM_EXTEND: string = '[\\p{Grapheme_Extend}\\p{Emoji_Modifier}\\p{Mc}]';
const MONOGRAM_PICTURE: string = '\\p{Extended_Pictographic}' + MONOGRAM_EXTEND +
  '*(?:\\u200D\\p{Extended_Pictographic}' + MONOGRAM_EXTEND + '*)*';
const MONOGRAM_GRAPHEME: RegExp = new RegExp('^(?:\\r\\n|\\p{Regional_Indicator}{2}|' +
  MONOGRAM_PICTURE + '|[^\\p{Cc}\\p{Cf}])' + MONOGRAM_EXTEND + '*(?:\\u200D)?|^[\\s\\S]', 'u');

export function nameMonogram(name: string): string {
  const letter = MONOGRAM_LETTER.exec(name);
  if (letter !== null) {
    return letter[0].toUpperCase();
  }
  return MONOGRAM_GRAPHEME.exec(name)?.[0] ?? '';
}
