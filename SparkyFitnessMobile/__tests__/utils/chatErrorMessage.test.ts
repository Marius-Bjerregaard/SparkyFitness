import i18n from '../../src/localization/i18n';
import {
  ChatConnectionError,
  PrematureChatClose,
} from '../../src/services/api/chatTransport';
import { describeChatError } from '../../src/utils/chatErrorMessage';

jest.mock('expo/fetch', () => ({ fetch: jest.fn() }));
jest.mock('@assistant-ui/react-ai-sdk', () => ({
  AssistantChatTransport: class {},
}));

const describeIt = (error: unknown) => describeChatError(error, i18n.t);
const httpError = (statusCode: number, message: string) => ({
  code: 'AI_APICallError',
  message,
  statusCode,
});

describe('describeChatError', () => {
  it('unpacks the JSON body of a rejected request', () => {
    expect(
      describeIt(httpError(429, '{"error":"Too many active chat turns."}'))
        .message
    ).toBe('Too many active chat turns.');
  });

  it.each([
    '{"error":"API key missing for selected AI service."}',
    'Incorrect API key provided: sk-abc***def.',
    'invalid x-api-key',
  ])('points to AI settings for a key problem: %s', (message) => {
    const result = describeIt({ message });
    expect(result.message).toMatch(/no valid API key/);
    expect(result.message).not.toContain('sk-');
    expect(result.offerAiSettings).toBe(true);
  });

  it('points to AI settings when the server keeps the cause to itself', () => {
    // What a resumable turn answers for a missing key.
    const result = describeIt(
      httpError(
        422,
        '{"error":"The AI service could not complete the request."}'
      )
    );
    expect(result.message).toMatch(/Check its API key and model/);
    expect(result.offerAiSettings).toBe(true);
  });

  it("shows a provider 400 in the provider's own words", () => {
    expect(
      describeIt(new Error('The model `gpt-x` does not exist.'))
    ).toMatchObject({
      message: 'The model `gpt-x` does not exist.',
      offerAiSettings: true,
    });
  });

  it('does not call a used-up quota a key problem', () => {
    const message = 'You exceeded the quota for your API key.';
    expect(describeIt(new Error(message)).message).toBe(message);
  });

  it.each([
    [502, '<html><body><h1>502 Bad Gateway</h1></body></html>'],
    [500, '{"error":"Internal Server Error"}'],
    [404, '<html>nginx</html>'],
    [404, ''],
  ])('replaces a %s page that explains nothing', (status, body) => {
    expect(describeIt(httpError(status, body)).message).toBe(
      `Your server could not handle the message (error ${status}). Tap Retry in a moment.`
    );
  });

  it('reports a rejected login and an oversized message', () => {
    expect(describeIt(httpError(401, '')).sessionExpired).toBe(true);
    expect(describeIt(httpError(413, '')).message).toMatch(/too large/);
  });

  it('recognizes a lost connection as an Error and as a message error', () => {
    for (const error of [
      new ChatConnectionError('The network connection was lost.'),
      new PrematureChatClose(),
      { code: 'ChatConnectionError', message: '' },
    ]) {
      expect(describeIt(error).message).toMatch(/Could not reach your server/);
    }
  });

  it('falls back when there is nothing to show', () => {
    expect(describeIt(undefined).message).toMatch(/Something went wrong/);
    expect(describeIt('').message).toMatch(/Something went wrong/);
  });
});
