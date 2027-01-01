import { chatTurnIdOf, pendingChatTurnOf } from '@workspace/shared';

type Message = { role: string; metadata?: unknown };

// The server returns 503 while a running turn exceeds its replay buffer.
// Leave the foreground reader cancellable during the documented two-second delay.
function waitForHistory(signal: AbortSignal) {
  return new Promise<void>((resolve) => {
    function done() {
      clearTimeout(timer);
      signal.removeEventListener('abort', done);
      resolve();
    }
    const timer = setTimeout(done, 2000);
    signal.addEventListener('abort', done);
    if (signal.aborted) done();
  });
}

export type TerminalChatTurn = { terminal: true; error?: string };

export async function recoverChatTurn<T extends Message>(
  id: string,
  signal: AbortSignal,
  read: () => Promise<T[]>,
  attach: () => Promise<'closed' | 'pending' | 'expired' | TerminalChatTurn>
): Promise<T[] | TerminalChatTurn | undefined> {
  let status: Awaited<ReturnType<typeof attach>> | undefined;
  while (!signal.aborted) {
    const history = await read();
    if (signal.aborted) return;
    if (history.some((m) => m.role === 'assistant' && chatTurnIdOf(m) === id))
      return history;
    if (!history.some((m) => pendingChatTurnOf(m) === id)) return;
    if (status === 'closed' || status === 'expired') {
      // The screen uses its localized error/retry message for an expired turn.
      throw new Error();
    }
    status = await attach();
    if (typeof status === 'object') return status;
    if (status === 'pending') await waitForHistory(signal);
  }
}
