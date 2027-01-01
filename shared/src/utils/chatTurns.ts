type Message = { role: string; metadata?: unknown };

/** The chat turn a saved message belongs to, when its metadata names one. */
export function chatTurnIdOf(
  message: Message,
  key: 'turnId' | 'pendingTurnId' = 'turnId'
) {
  const metadata = message.metadata;
  if (!metadata || typeof metadata !== 'object') return;
  const id: unknown = Reflect.get(metadata, key);
  return typeof id === 'string' &&
    /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(id)
    ? id
    : undefined;
}

/**
 * The turn a saved message still waits on: a prompt with no answer yet, or a
 * reply whose approved calls are still running. A failed turn counts, because
 * only asking the server about it says why it failed.
 */
export function pendingChatTurnOf(message: Message) {
  if (message.role === 'assistant')
    return chatTurnIdOf(message, 'pendingTurnId');
  if (message.role !== 'user') return;
  const metadata = message.metadata;
  if (
    metadata &&
    typeof metadata === 'object' &&
    'turnState' in metadata &&
    (metadata.turnState === 'cancelled' || metadata.turnState === 'complete')
  )
    return;
  return chatTurnIdOf(message);
}

/** The turn to recover when a chat is opened with this history. */
export function pendingHistoryTurn(messages: readonly Message[]) {
  const last = messages.at(-1);
  return last && pendingChatTurnOf(last);
}
