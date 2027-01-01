import type { UIMessageChunk } from 'ai';
import { generateClientId } from './generateClientId';

/** What the server says about a turn: its stream, or why there is none. */
export type ChatTurnReply =
  | ReadableStream<UIMessageChunk>
  /** The answer is saved and can only be read from the history. */
  | 'finished'
  | 'cancelled'
  | 'unknown'
  /** It can't tell yet: still running without a replay, or a server error. */
  | 'busy'
  | { error: string };

/** Ends a turn here: asking the server again would not change anything. */
export class ChatTurnOverError extends Error {
  /** The chat runtime takes an AbortError for a stop, not for a failure. */
  static stopped() {
    const error = new ChatTurnOverError('The answer was stopped.');
    error.name = 'AbortError';
    return error;
  }
}

/** The server failed the request that carried the message, and said why. */
export class ChatSendError extends Error {}

function readField(body: string, field: 'error' | 'cancelled'): unknown {
  try {
    const parsed: unknown = JSON.parse(body);
    return parsed && typeof parsed === 'object'
      ? Reflect.get(parsed, field)
      : undefined;
  } catch {
    // A proxy answers with HTML or plain text.
    return undefined;
  }
}

/** The server's own message from an error body, else the body as it is. */
export const chatErrorText = (body: string) => {
  const error = readField(body, 'error');
  return typeof error === 'string' && error ? error : body;
};

/** Reads a response of the turn's stream route that is not the stream. */
export function chatTurnReplyFrom(status: number, body: string): ChatTurnReply {
  if (status === 410) {
    return readField(body, 'cancelled') === true ? 'cancelled' : 'finished';
  }
  if (status === 422) return { error: chatErrorText(body) };
  if (status === 404) return 'unknown';
  if (status === 429 || status >= 500) return 'busy';
  throw new ChatTurnOverError(chatErrorText(body) || `HTTP ${status}`);
}

const RETRY_MS = 2000;
// The server writes at least every 15 seconds while a turn runs.
const SILENCE_MS = 20_000;
// A turn runs for five minutes at most, so six settles every one of them.
const MAX_RETRIES = 180;
// A message that may never have arrived is given up on sooner.
const MAX_UNSENT_RETRIES = 15;

/** Runs `onWake` when the page is shown again or the network returns. */
function listenForWake(onWake: () => void) {
  const onVisible = () => {
    if (document.visibilityState === 'visible') onWake();
  };
  document.addEventListener('visibilitychange', onVisible);
  window.addEventListener('online', onWake);
  return () => {
    document.removeEventListener('visibilitychange', onVisible);
    window.removeEventListener('online', onWake);
  };
}

function pause(signal: AbortSignal) {
  return new Promise<void>((resolve) => {
    const done = () => {
      clearTimeout(timer);
      stopListening();
      signal.removeEventListener('abort', done);
      resolve();
    };
    const timer = setTimeout(done, RETRY_MS);
    const stopListening = listenForWake(done);
    signal.addEventListener('abort', done);
    if (signal.aborted) done();
  });
}

export interface ChatTurnChunksOptions {
  /** Aborted when nobody is watching any more. The turn itself goes on. */
  signal: AbortSignal;
  /**
   * Posts the message. Called once at most: whatever happens to the request,
   * only `attach` is asked after it, so nothing is ever sent twice.
   */
  send?: (signal: AbortSignal) => Promise<ChatTurnReply>;
  /** Asks for the turn's stream, from its first chunk. */
  attach: (signal: AbortSignal) => Promise<ChatTurnReply>;
  /** When the connection last carried anything, keep-alives included. */
  lastHeardAt: () => number;
  /** Shows the saved history in place of what is on the screen. */
  reload: () => Promise<void>;
  /**
   * Waits for the end and then reloads, instead of passing the chunks on. An
   * approved call changes a reply that is already on the screen, and only the
   * saved reply has all of its parts.
   */
  quiet?: boolean;
  /** The turn is over, so there is nothing left to stop or to follow. */
  onEnd: () => void;
  texts: { notSent: string; unreachable: string };
}

/**
 * The chunks of one turn, over as many connections as it takes. The server
 * replays a turn from its first chunk, so after a dropped connection the ones
 * already passed on are skipped and the answer goes on where it was.
 */
export async function* chatTurnChunks({
  signal,
  send,
  attach,
  lastHeardAt,
  reload,
  quiet = false,
  onEnd,
  texts,
}: ChatTurnChunksOptions): AsyncGenerator<UIMessageChunk, void> {
  let passedOn = 0;
  let retries = 0;
  let ended = false;
  let failure: UIMessageChunk | undefined;
  let accepted = !send;
  let notFound = false;
  // What went wrong with the request that carried the message.
  let sendError: unknown;
  let open = send ?? attach;

  for (;;) {
    // A dropped connection is replaced at once; anything after that waits.
    let wait = true;
    const connection = new AbortController();
    const hangUp = () => connection.abort();
    signal.addEventListener('abort', hangUp);
    // A suspended page can wake up to a connection that died without an error.
    // The keep-alives tell: a live one is never silent for this long.
    const openedAt = Date.now();
    const stopListening = listenForWake(() => {
      if (Date.now() - Math.max(openedAt, lastHeardAt()) > SILENCE_MS) hangUp();
    });
    try {
      signal.throwIfAborted();
      const reply = await open(connection.signal);
      if (reply === 'busy') {
        accepted = true;
      } else if (reply === 'cancelled') {
        onEnd();
        throw ChatTurnOverError.stopped();
      } else if (reply === 'unknown' && !notFound) {
        // The message can still be on its way.
        notFound = true;
      } else if (reply === 'unknown' && send) {
        onEnd();
        if (passedOn > 0) throw new ChatTurnOverError(texts.unreachable);
        throw new ChatTurnOverError(
          sendError instanceof ChatSendError ? sendError.message : texts.notSent
        );
      } else if (reply === 'finished' || reply === 'unknown') {
        onEnd();
        await reload();
        return;
      } else if ('error' in reply) {
        onEnd();
        if (quiet) await reload();
        // The error needs an answer to stand under, as it gets in a live turn.
        else if (passedOn === 0)
          yield { type: 'start', messageId: generateClientId() };
        yield { type: 'error', errorText: reply.error };
        return;
      } else {
        accepted = true;
        const reader = reply.getReader();
        const hangUpReader = () => void reader.cancel().catch(() => {});
        connection.signal.addEventListener('abort', hangUpReader);
        try {
          for (let position = 1; ; position += 1) {
            const { done, value } = await reader.read();
            if (done) break;
            if (position <= passedOn) continue;
            passedOn = position;
            retries = 0;
            if (value.type === 'abort') {
              onEnd();
              throw ChatTurnOverError.stopped();
            }
            if (value.type === 'finish' || value.type === 'error') {
              ended = true;
              onEnd();
            }
            if (!quiet) yield value;
            else if (value.type === 'error') failure = value;
          }
        } finally {
          hangUpReader();
        }
        if (ended) {
          if (quiet) await reload();
          if (failure) yield failure;
          return;
        }
        wait = retries > 0;
      }
    } catch (error) {
      if (signal.aborted || error instanceof ChatTurnOverError) throw error;
      // The metadata after the last chunk is not worth another connection.
      if (ended && !quiet) return;
      sendError ??= error;
      wait = retries > 0;
    } finally {
      stopListening();
      signal.removeEventListener('abort', hangUp);
    }
    open = attach;
    retries += 1;
    if (retries > (accepted ? MAX_RETRIES : MAX_UNSENT_RETRIES))
      throw new ChatTurnOverError(texts.unreachable);
    if (wait) await pause(signal);
  }
}

/** Hands the chunks to the chat runtime, which reads streams. */
export function chatTurnStream(
  chunks: AsyncGenerator<UIMessageChunk, void>,
  onCancel: () => void
) {
  return new ReadableStream<UIMessageChunk>({
    async pull(controller) {
      try {
        const { done, value } = await chunks.next();
        if (done) controller.close();
        else controller.enqueue(value);
      } catch (error) {
        controller.error(error);
      }
    },
    cancel() {
      onCancel();
      void chunks.return();
    },
  });
}
