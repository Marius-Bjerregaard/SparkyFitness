import { useCallback, useEffect, useState } from 'react';
import { pendingHistoryTurn } from '@workspace/shared';
import { HttpApiError } from '@/api/api';
import { stopChatTurn } from '@/api/Chatbot/sparkyChatService';
import { ActiveChatTurn, ChatTurnTransport } from '@/utils/chatTurnTransport';

// Both outlive the chat, which unmounts each time it is closed.
/** Stopped here, though the history may not say so yet. */
const stoppedTurns = new Set<string>();
/** Turns still being answered after their chat was closed. */
const followedTurns = new Map<string, AbortController>();

async function followClosedChat(turnId: string, onSettled: () => void) {
  const following = new AbortController();
  followedTurns.set(turnId, following);
  const transport = new ChatTurnTransport({
    turn: new ActiveChatTurn(turnId),
    texts: { notSent: '', unreachable: '' },
  });
  try {
    await transport.waitForEnd(turnId, following.signal);
  } catch {
    // How it went is shown when the chat is opened again.
  }
  if (followedTurns.get(turnId) === following) followedTurns.delete(turnId);
  if (!following.signal.aborted) onSettled();
}

async function stopTurn(turnId: string) {
  for (let attempt = 1; ; attempt += 1) {
    try {
      return await stopChatTurn(turnId);
    } catch (error) {
      // A server without this route stops when the connection closes.
      if (error instanceof HttpApiError && error.status === 404) return;
      if (attempt === 3) throw error;
      await new Promise((resolve) => setTimeout(resolve, 2000));
    }
  }
}

/**
 * The turn an open chat waits on. Starts with the one its history left
 * unanswered, and keeps an eye on it after the chat is closed, so that what
 * the assistant logs meanwhile shows in the diary. Only `stop` stops it.
 */
export function useChatTurn(
  history: readonly { role: string; metadata?: unknown }[],
  onSettled: () => void,
  onStopFailed: () => void
) {
  const [turn] = useState(() => {
    const id = pendingHistoryTurn(history);
    return new ActiveChatTurn(
      id && stoppedTurns.has(id) ? undefined : id,
      history.at(-1)?.role === 'assistant'
    );
  });

  useEffect(() => {
    if (turn.id) followedTurns.get(turn.id)?.abort();
    return () => {
      if (turn.id) void followClosedChat(turn.id, onSettled);
    };
  }, [turn, onSettled]);

  const stop = useCallback(() => {
    const { id } = turn;
    if (!id) return;
    stoppedTurns.add(id);
    turn.end(id);
    stopTurn(id).catch(onStopFailed);
  }, [turn, onStopFailed]);

  return { turn, stop };
}
