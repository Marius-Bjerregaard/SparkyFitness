import { chatAnswerPreview } from '../../src/utils/chatAnswerPreview';

it('turns Markdown into one line of plain text', () => {
  expect(
    chatAnswerPreview(
      '## Your week\n\nYou ate **1,850 kcal** a day, see [the report](https://x.y).\n\n- *Protein*: `120 g`\n- Fat: 60 g'
    )
  ).toBe(
    'Your week You ate 1,850 kcal a day, see the report. Protein: 120 g Fat: 60 g'
  );
});

it('turns a line break into a space and keeps comparisons', () => {
  expect(chatAnswerPreview('Fat: 60 g<br>Fiber < 20 g, protein > 90 g')).toBe(
    'Fat: 60 g Fiber < 20 g, protein > 90 g'
  );
});

it('leaves out tables and code', () => {
  expect(
    chatAnswerPreview(
      'Here it is:\n\n| Day | kcal |\n|---|---|\n| Mon | 1800 |\n\n```json\n{"a": 1}\n```\n\nWell done.'
    )
  ).toBe('Here it is: Well done.');
  expect(chatAnswerPreview('```\nunfinished')).toBe('');
});

it('cuts a long answer at a word, never inside an emoji', () => {
  const words = chatAnswerPreview('protein '.repeat(50));
  expect(words.length).toBeLessThanOrEqual(140);
  expect(words).toMatch(/protein…$/);
  expect(chatAnswerPreview('💪'.repeat(200))).toBe(`${'💪'.repeat(139)}…`);
});
