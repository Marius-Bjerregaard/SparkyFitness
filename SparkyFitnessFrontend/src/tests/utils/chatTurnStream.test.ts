import { ReadableStream as NodeReadableStream } from 'node:stream/web';
import type { UIMessageChunk } from 'ai';
import {
  ChatSendError,
  ChatTurnOverError,
  chatTurnChunks,
  chatTurnReplyFrom,
  type ChatTurnChunksOptions,
  type ChatTurnReply,
} from '@/utils/chatTurnStream';

const word = (delta: string): UIMessageChunk => ({
  type: 'text-delta',
  id: 't',
  delta,
});
const start: UIMessageChunk = { type: 'start', messageId: 'answer' };
const finish: UIMessageChunk = { type: 'finish' };
const answer = [start, word('one '), word('two '), word('three'), finish];

/** Delivers the chunks and then ends, or breaks like a lost connection. */
function connection(chunks: UIMessageChunk[], lost = false) {
  const left = [...chunks];
  return new NodeReadableStream<UIMessageChunk>({
    pull(controller) {
      const next = left.shift();
      if (next) controller.enqueue(next);
      else if (lost) controller.error(new TypeError('network error'));
      else controller.close();
    },
  }) as unknown as ReadableStream<UIMessageChunk>;
}

const replies = (...list: (ChatTurnReply | Error)[]) =>
  jest.fn(async () => {
    const next = list.length > 1 ? list.shift() : list[0];
    if (next instanceof Error) throw next;
    return next as ChatTurnReply;
  });

function follow(options: Partial<ChatTurnChunksOptions>) {
  const reload = jest.fn(async () => {});
  const onEnd = jest.fn();
  const readAlong = async () => {
    const seen: UIMessageChunk[] = [];
    for await (const chunk of chatTurnChunks({
      signal: new AbortController().signal,
      attach: replies('unknown'),
      lastHeardAt: () => 0,
      reload,
      onEnd,
      texts: { notSent: 'not sent', unreachable: 'unreachable' },
      ...options,
    }))
      seen.push(chunk);
    return seen;
  };
  /** Reads to the end, with the waiting in between done at once. */
  const read = async () => {
    const reading = readAlong();
    reading.catch(() => {});
    await jest.advanceTimersByTimeAsync(60_000);
    return reading;
  };
  return { read, readAlong, reload, onEnd };
}

describe('chatTurnChunks', () => {
  beforeEach(() => {
    jest.useFakeTimers({ doNotFake: ['nextTick', 'queueMicrotask'] });
  });
  afterEach(() => {
    jest.useRealTimers();
  });

  it('goes on where a dropped connection left off, without sending again', async () => {
    const send = replies(connection(answer.slice(0, 3), true));
    const attach = replies(new TypeError('offline'), connection(answer));
    const { read, reload } = follow({ send, attach });
    expect(await read()).toEqual(answer);
    expect(send).toHaveBeenCalledTimes(1);
    expect(attach).toHaveBeenCalledTimes(2);
    expect(reload).not.toHaveBeenCalled();
  });

  it('takes a stream that closes before its last chunk for a dropped one', async () => {
    const send = replies(connection(answer.slice(0, 2)));
    const { read } = follow({ send, attach: replies(connection(answer)) });
    expect(await read()).toEqual(answer);
  });

  it('streams a turn that was found unanswered', async () => {
    const { read, onEnd } = follow({ attach: replies(connection(answer)) });
    expect(await read()).toEqual(answer);
    expect(onEnd).toHaveBeenCalled();
  });

  it('shows the history when the answer can no longer be replayed', async () => {
    const attach = replies('busy', 'busy', 'finished');
    const { read, reload } = follow({ attach });
    expect(await read()).toEqual([]);
    expect(attach).toHaveBeenCalledTimes(3);
    expect(reload).toHaveBeenCalledTimes(1);
  });

  it('reads the history again when that failed', async () => {
    const reload = jest
      .fn<Promise<void>, []>()
      .mockRejectedValueOnce(new Error('offline'))
      .mockResolvedValue();
    await follow({ attach: replies('finished'), reload }).read();
    expect(reload).toHaveBeenCalledTimes(2);
  });

  it('waits for an approved call and then shows the history', async () => {
    const { read, reload } = follow({
      quiet: true,
      attach: replies(connection(answer)),
    });
    expect(await read()).toEqual([]);
    expect(reload).toHaveBeenCalledTimes(1);
  });

  it('reports why a turn failed while nobody was connected', async () => {
    const attach = replies({ error: 'Invalid API key' });
    const { read, onEnd } = follow({ attach });
    expect(await read()).toEqual([
      { type: 'start', messageId: expect.any(String) },
      { type: 'error', errorText: 'Invalid API key' },
    ]);
    expect(onEnd).toHaveBeenCalled();
  });

  it('ends as stopped, not as failed, when it was stopped elsewhere', async () => {
    for (const reply of ['cancelled', connection([start, { type: 'abort' }])]) {
      const attach = replies(reply as ChatTurnReply);
      await expect(follow({ attach }).read()).rejects.toMatchObject({
        name: 'AbortError',
      });
    }
  });

  it('asks twice before it says that a message did not arrive', async () => {
    const send = replies(new TypeError('Failed to fetch'));
    const attach = replies('unknown');
    await expect(follow({ send, attach }).read()).rejects.toThrow('not sent');
    expect(attach).toHaveBeenCalledTimes(2);
    expect(send).toHaveBeenCalledTimes(1);
  });

  it("shows the server's own error when it refused the message", async () => {
    const attach = replies('unknown');
    await expect(
      follow({ send: replies(new ChatSendError('No model')), attach }).read()
    ).rejects.toThrow('No model');
    attach.mockClear();
    await expect(
      follow({
        send: replies(new ChatTurnOverError('Too many')),
        attach,
      }).read()
    ).rejects.toThrow('Too many');
    expect(attach).not.toHaveBeenCalled();
  });

  it('gives up on a server that stays away, but leaves the turn to follow', async () => {
    const { read, onEnd } = follow({
      send: replies(new TypeError('Failed to fetch')),
      attach: replies(new TypeError('Failed to fetch')),
    });
    await expect(read()).rejects.toThrow('unreachable');
    expect(onEnd).not.toHaveBeenCalled();
  });

  it('only lets go of the turn when the chat is left', async () => {
    const leaving = new AbortController();
    const onEnd = jest.fn();
    const attach = jest.fn(
      (signal: AbortSignal) =>
        new Promise<ChatTurnReply>((_, reject) =>
          signal.addEventListener('abort', () => reject(signal.reason))
        )
    );
    const reading = follow({
      attach,
      onEnd,
      signal: leaving.signal,
    }).readAlong();
    leaving.abort();
    await expect(reading).rejects.toMatchObject({ name: 'AbortError' });
    expect(attach).toHaveBeenCalledTimes(1);
    expect(onEnd).not.toHaveBeenCalled();
  });

  it('replaces a connection that died while the page was suspended', async () => {
    const silent = new NodeReadableStream<UIMessageChunk>({
      start: (controller) => controller.enqueue(start),
    }) as unknown as ReadableStream<UIMessageChunk>;
    const attach = replies(silent, connection(answer));
    const reading = follow({ attach }).readAlong();
    await jest.advanceTimersByTimeAsync(5000);
    document.dispatchEvent(new Event('visibilitychange'));
    expect(attach).toHaveBeenCalledTimes(1);
    await jest.advanceTimersByTimeAsync(20_000);
    document.dispatchEvent(new Event('visibilitychange'));
    expect(await reading).toEqual(answer);
    expect(attach).toHaveBeenCalledTimes(2);
  });
});

it('reads what the turn routes answer', () => {
  expect(chatTurnReplyFrom(410, 'Gone')).toBe('finished');
  expect(chatTurnReplyFrom(410, '{"cancelled":true}')).toBe('cancelled');
  expect(chatTurnReplyFrom(422, '{"error":"Timed out"}')).toEqual({
    error: 'Timed out',
  });
  expect(chatTurnReplyFrom(404, 'Not Found')).toBe('unknown');
  expect(chatTurnReplyFrom(503, 'Service Unavailable')).toBe('busy');
  expect(() => chatTurnReplyFrom(401, '{"error":"Signed out"}')).toThrow(
    'Signed out'
  );
});
