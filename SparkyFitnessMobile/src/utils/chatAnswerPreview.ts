import { journalPlainText } from '@workspace/shared';

const MAX_PREVIEW_LENGTH = 140;

/** The start of an answer as one line of plain text, for a notification. */
export function chatAnswerPreview(markdown: string): string {
  const text = journalPlainText(
    markdown
      // Code and tables are unreadable on one line.
      .replace(/^[ \t]*```[\s\S]*?(?:^[ \t]*```[ \t]*$|$(?![\s\S]))/gm, '')
      .replace(/^[ \t]*\|.*$/gm, '')
      .replace(/<br\s*\/?>/gi, ' ')
  )
    .replace(/\\([\\`*_{}[\]()#+\-.!|>~])/g, '$1')
    .replace(/\s+/g, ' ')
    .trim();
  // By character, so an emoji is never cut in half.
  const characters = Array.from(text);
  if (characters.length <= MAX_PREVIEW_LENGTH) return text;
  const start = characters.slice(0, MAX_PREVIEW_LENGTH - 1).join('');
  const lastSpace = start.lastIndexOf(' ');
  return `${(lastSpace > start.length / 2 ? start.slice(0, lastSpace) : start).replace(/[\s,;:.]+$/, '')}…`;
}
