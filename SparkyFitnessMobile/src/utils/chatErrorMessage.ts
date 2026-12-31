import type { TFunction } from 'i18next';
import { providerDetailText } from '@workspace/shared';
import { ChatConnectionError } from '../services/api/chatTransport';

export interface ChatErrorDescription {
  message: string;
  /** The cause can be the AI service's key, model or address. */
  offerAiSettings: boolean;
  /** Our own server no longer accepts the login. */
  sessionExpired: boolean;
}

// What the server sends when it keeps the cause to itself. A resumable turn
// also answers this for a missing API key, so the text has to point there.
const GENERIC_SERVICE_ERROR =
  /^the ai service could not complete the request\.?$/i;
const TIMED_OUT = /^the chat request timed out\.?$/i;
const LIMIT_REACHED = /quota|billing|credit|rate.?limit|too many requests/i;
const KEY_REJECTED =
  /api[\s_-]?key|unauthori[sz]ed|authentication[\s_](?:error|fail)/i;

function readError(error: unknown) {
  if (typeof error !== 'object' || error === null) {
    return { text: typeof error === 'string' ? error : '' };
  }
  const { message, statusCode, code } = error as {
    message?: unknown;
    statusCode?: unknown;
    code?: unknown;
  };
  return {
    text: typeof message === 'string' ? message : '',
    statusCode: typeof statusCode === 'number' ? statusCode : undefined,
    code,
  };
}

const isJson = (text: string): boolean => {
  try {
    JSON.parse(text);
    return true;
  } catch {
    return false;
  }
};

/**
 * The text for a failed chat turn. It takes both shapes a failure has: the
 * Error the runtime reports, and the plain `{ code, message, statusCode }` that
 * assistant-ui keeps on the message. For a rejected request the message is the
 * raw response body, so JSON and proxy error pages have to be unpacked here.
 */
export function describeChatError(
  error: unknown,
  t: TFunction
): ChatErrorDescription {
  const { text, statusCode, code } = readError(error);
  const describe = (
    message: string,
    flags: Partial<Omit<ChatErrorDescription, 'message'>> = {}
  ): ChatErrorDescription => ({
    message,
    offerAiSettings: false,
    sessionExpired: false,
    ...flags,
  });

  if (
    error instanceof ChatConnectionError ||
    code === ChatConnectionError.errorName
  ) {
    return describe(
      t('chat.errors.connection', {
        defaultValue:
          'Could not reach your server. Check your connection, then tap Retry.',
      })
    );
  }
  if (statusCode === 401) {
    return describe(
      t('chat.errors.signedOut', {
        defaultValue:
          'Your server no longer accepts this login. Sign in again, then tap Retry.',
      }),
      { sessionExpired: true }
    );
  }
  if (statusCode === 413) {
    return describe(
      t('chat.errors.tooLarge', {
        defaultValue:
          'The message is too large for your server. Try with fewer photos.',
      })
    );
  }

  const detail = providerDetailText(text);
  if (KEY_REJECTED.test(detail) && !LIMIT_REACHED.test(detail)) {
    return describe(
      t('chat.errors.apiKey', {
        defaultValue:
          'The AI service has no valid API key. Check the key in AI settings, then tap Retry.',
      }),
      { offerAiSettings: true }
    );
  }
  if (TIMED_OUT.test(detail)) {
    return describe(
      t('chat.errors.timedOut', {
        defaultValue: 'The AI service took too long to answer. Tap Retry.',
      })
    );
  }
  if (GENERIC_SERVICE_ERROR.test(detail)) {
    return describe(
      t('chat.errors.service', {
        defaultValue:
          'The AI service could not answer. Check its API key and model in AI settings, then tap Retry.',
      }),
      { offerAiSettings: true }
    );
  }
  // A proxy's error page or a bare "Internal Server Error" explains nothing.
  if (
    statusCode !== undefined &&
    (statusCode >= 500 || !isJson(text) || !detail)
  ) {
    return describe(
      t('chat.errors.server', {
        defaultValue:
          'Your server could not handle the message (error {{status}}). Tap Retry in a moment.',
        status: statusCode,
      })
    );
  }
  if (!detail) {
    return describe(
      t('chat.errorRetry', {
        defaultValue: 'Something went wrong. Tap retry to try again.',
      })
    );
  }
  // The provider's own words, such as a model that does not exist. Without a
  // status it came through the stream, so it is about the AI service.
  return describe(detail, { offerAiSettings: statusCode === undefined });
}
