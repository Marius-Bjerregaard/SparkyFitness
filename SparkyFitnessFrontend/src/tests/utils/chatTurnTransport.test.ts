import { ReadableStream as NodeReadableStream } from 'node:stream/web';
import { ActiveChatTurn, ChatTurnTransport } from '@/utils/chatTurnTransport';

const mockPost = jest.fn();

jest.mock('ai', () => ({
  APICallError: {
    isInstance: (error: object) => 'statusCode' in error,
  },
}));
jest.mock('@assistant-ui/react-ai-sdk', () => ({
  AssistantChatTransport: class {
    sendMessages(options: unknown) {
      return mockPost(options);
    }
  },
}));

const uuid = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const answer = (...types: string[]) =>
  new NodeReadableStream({
    start(controller) {
      for (const type of types) controller.enqueue({ type });
      controller.close();
    },
  });

function chat() {
  const turn = new ActiveChatTurn();
  const transport = new ChatTurnTransport({
    turn,
    texts: { notSent: 'not sent', unreachable: 'unreachable' },
  });
  const send = (abortSignal?: AbortSignal) =>
    transport.sendMessages({
      trigger: 'submit-message',
      chatId: 'chat',
      messageId: undefined,
      messages: [],
      abortSignal,
      body: { coachId: 'coach' },
    });
  return { turn, transport, send };
}

async function readAll(stream: ReadableStream<{ type: string }>) {
  const types: string[] = [];
  const reader = stream.getReader();
  for (;;) {
    const { done, value } = await reader.read();
    if (done) return types;
    types.push(value.type);
  }
}

describe('ChatTurnTransport', () => {
  const fetchMock = jest.fn();
  const realFetch = globalThis.fetch;
  const realStream = globalThis.ReadableStream;
  beforeEach(() => {
    mockPost.mockReset();
    fetchMock.mockReset();
    globalThis.fetch = fetchMock;
    globalThis.ReadableStream =
      NodeReadableStream as unknown as typeof ReadableStream;
  });
  afterEach(() => {
    globalThis.fetch = realFetch;
    globalThis.ReadableStream = realStream;
  });

  it('gives each message a turn id of its own', async () => {
    const { turn, send } = chat();
    const ids: string[] = [];
    mockPost.mockImplementation(async ({ body }) => {
      ids.push(body.turnId);
      expect(turn.id).toBe(body.turnId);
      expect(body.coachId).toBe('coach');
      return answer('start', 'finish');
    });
    expect(await readAll(await send())).toEqual(['start', 'finish']);
    await readAll(await send());
    expect(ids).toEqual([
      expect.stringMatching(uuid),
      expect.stringMatching(uuid),
    ]);
    expect(ids[0]).not.toBe(ids[1]);
    expect(turn.id).toBeUndefined();
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('leaves the request and the turn alone when the chat is closed', async () => {
    const { turn, send } = chat();
    let respond = (_: unknown) => {};
    mockPost.mockReturnValue(new Promise((resolve) => (respond = resolve)));
    const leaving = new AbortController();
    const reading = readAll(await send(leaving.signal));
    leaving.abort();
    await expect(reading).rejects.toMatchObject({ name: 'AbortError' });
    expect(mockPost.mock.calls[0][0].abortSignal).toBeUndefined();
    expect(turn.id).toBe(mockPost.mock.calls[0][0].body.turnId);

    // Its late answer is let go of, so the connection closes.
    const late = { cancel: jest.fn(async () => {}) };
    respond(late);
    await new Promise((resolve) => setTimeout(resolve));
    expect(late.cancel).toHaveBeenCalled();
  });

  it('asks for the same turn after the connection is lost', async () => {
    const { send } = chat();
    mockPost.mockRejectedValue(new TypeError('Failed to fetch'));
    fetchMock.mockResolvedValue({
      ok: false,
      status: 422,
      text: async () => '{"error":"Timed out"}',
    });
    expect(await readAll(await send())).toEqual(['start', 'error']);
    expect(mockPost).toHaveBeenCalledTimes(1);
    expect(fetchMock).toHaveBeenCalledWith(
      `/api/chat/turns/${mockPost.mock.calls[0][0].body.turnId}/stream`,
      expect.anything()
    );
  });

  it('follows a message that a proxy gave up on, but not a refused one', async () => {
    const { send } = chat();
    mockPost.mockRejectedValue({ statusCode: 504, responseBody: '<html>' });
    fetchMock.mockResolvedValue({
      ok: false,
      status: 410,
      text: async () => 'Gone',
    });
    expect(await readAll(await send())).toEqual([]);
    expect(fetchMock).toHaveBeenCalledTimes(1);

    mockPost.mockRejectedValue({
      statusCode: 429,
      responseBody: '{"error":"Too many active chat turns."}',
    });
    await expect(readAll(await send())).rejects.toThrow(
      'Too many active chat turns.'
    );
    expect(fetchMock).toHaveBeenCalledTimes(1);
  });

  it('has nothing to resume unless a turn is waiting', async () => {
    const { transport } = chat();
    expect(await transport.reconnectToStream({ chatId: 'chat' })).toBeNull();
  });
});
