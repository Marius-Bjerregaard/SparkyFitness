import { act, renderHook, waitFor } from '@testing-library/react';
import { HttpApiError } from '@/api/api';
import { useChatTurn } from '@/hooks/AI/useChatTurn';

const mockStop = jest.fn();
const mockWaitForEnd = jest.fn();

jest.mock('@/api/Chatbot/sparkyChatService', () => ({
  stopChatTurn: (id: string) => mockStop(id),
}));
jest.mock('@/utils/chatTurnTransport', () => ({
  ActiveChatTurn: class {
    constructor(
      public id?: string,
      public quiet = false
    ) {}
    end(id: string) {
      if (this.id === id) this.id = undefined;
    }
  },
  ChatTurnTransport: class {
    waitForEnd = (id: string, signal: AbortSignal) =>
      mockWaitForEnd(id, signal);
  },
}));

let count = 0;
const newId = () =>
  `c37bc122-75db-4e57-aac0-${String(++count).padStart(12, '0')}`;
const user = (turnId: string, turnState?: string) => ({
  role: 'user',
  metadata: { turnId, turnState },
});

function open(history: { role: string; metadata?: unknown }[]) {
  const onSettled = jest.fn();
  const onStopFailed = jest.fn();
  const view = renderHook(() => useChatTurn(history, onSettled, onStopFailed));
  return { ...view, onSettled, onStopFailed };
}

describe('useChatTurn', () => {
  beforeEach(() => {
    mockStop.mockReset().mockResolvedValue(undefined);
    mockWaitForEnd.mockReset().mockResolvedValue(undefined);
  });

  it('finds the turn that the history left unanswered', () => {
    const id = newId();
    expect(open([user(id)]).result.current.turn.id).toBe(id);
    // A failed one too: asking about it tells why.
    expect(open([user(id, 'failed')]).result.current.turn.id).toBe(id);
    expect(open([user(id, 'cancelled')]).result.current.turn.id).toBe(
      undefined
    );
    expect(
      open([user(id), { role: 'assistant', metadata: { turnId: id } }]).result
        .current.turn.id
    ).toBe(undefined);
  });

  it('waits quietly for a reply whose approved call is still running', () => {
    const id = newId();
    const { turn } = open([
      user(newId(), 'complete'),
      { role: 'assistant', metadata: { pendingTurnId: id } },
    ]).result.current;
    expect(turn).toMatchObject({ id, quiet: true });
  });

  it('does not stop the turn when the chat is closed, and refreshes the diary after it', async () => {
    const id = newId();
    let end = () => {};
    mockWaitForEnd.mockReturnValue(
      new Promise<void>((resolve) => (end = resolve))
    );
    const { unmount, onSettled } = open([user(id)]);
    unmount();
    expect(mockStop).not.toHaveBeenCalled();
    expect(mockWaitForEnd).toHaveBeenCalledWith(id, expect.anything());
    expect(onSettled).not.toHaveBeenCalled();
    end();
    await waitFor(() => expect(onSettled).toHaveBeenCalledTimes(1));
  });

  it('leaves the turn to the chat when that is opened again', async () => {
    const id = newId();
    open([user(id)]).unmount();
    const signal: AbortSignal = mockWaitForEnd.mock.calls[0][1];
    expect(signal.aborted).toBe(false);
    open([user(id)]);
    expect(signal.aborted).toBe(true);
  });

  it('follows nothing after a turn that is over', () => {
    const { result, unmount } = open([user(newId())]);
    result.current.turn.end(result.current.turn.id ?? '');
    unmount();
    expect(mockWaitForEnd).not.toHaveBeenCalled();
  });

  it('stops the turn on the server, and does not pick it up again', () => {
    const id = newId();
    const { result, unmount } = open([user(id)]);
    act(() => result.current.stop());
    expect(mockStop).toHaveBeenCalledWith(id);
    unmount();
    expect(mockWaitForEnd).not.toHaveBeenCalled();
    // The history can have been read before the server knew.
    expect(open([user(id)]).result.current.turn.id).toBe(undefined);
  });

  it('tries Stop again, and says so when it never gets through', async () => {
    jest.useFakeTimers();
    mockStop.mockRejectedValue(new Error('Failed to fetch'));
    const { result, onStopFailed } = open([user(newId())]);
    act(() => result.current.stop());
    await jest.advanceTimersByTimeAsync(5000);
    expect(mockStop).toHaveBeenCalledTimes(3);
    expect(onStopFailed).toHaveBeenCalledTimes(1);
    jest.useRealTimers();
  });

  it('takes a server without the route for stopped', async () => {
    mockStop.mockRejectedValue(new HttpApiError('Not found', 404));
    const { result, onStopFailed } = open([user(newId())]);
    await act(async () => result.current.stop());
    expect(mockStop).toHaveBeenCalledTimes(1);
    expect(onStopFailed).not.toHaveBeenCalled();
  });
});
