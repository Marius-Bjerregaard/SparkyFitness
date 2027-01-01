import * as Notifications from 'expo-notifications';
import { AppState, Platform } from 'react-native';
import { chatTurnIdOf } from '@workspace/shared';
import i18n, { ensureI18nInitialized } from '../localization/i18n';
import {
  useAppPreferencesStore,
  whenPreferencesHydrated,
} from '../stores/appPreferencesStore';
import { chatAnswerPreview } from '../utils/chatAnswerPreview';
import { addLog } from './LogService';
import { loadChatHistory, type ChatHistoryEntry } from './api/chatApi';
import {
  awaitedChatTurns,
  awaitedChatTurnsEpoch,
  dropAwaitedChatTurn,
  loadAwaitedChatTurns,
  restoreAwaitedChatTurn,
  type AwaitedChatTurn,
} from './chatAnswerTracker';
import {
  currentServerConfig,
  currentServerId,
} from './notificationServerScope';
import {
  CHAT_ANSWER_KIND,
  CHAT_ANSWERS_CHANNEL_ID,
  dismissDeliveredNotification,
  ensureChatAnswersChannel,
  hasNotificationPermission,
} from './notifications';
import type { ServerConfig } from './storage';

interface ChatAnswer {
  /** The last thing Sparky wrote, as Markdown; empty when it wrote nothing. */
  text: string;
  needsApproval: boolean;
}

function readAnswer(entry: ChatHistoryEntry): ChatAnswer {
  const parts: unknown[] = Array.isArray(entry.parts) ? entry.parts : [];
  let text = '';
  let needsApproval = false;
  for (const part of parts) {
    if (!part || typeof part !== 'object') continue;
    if ('state' in part && part.state === 'approval-requested') {
      needsApproval = true;
    }
    // What is written between tool calls is only on the way to the answer.
    if (
      'type' in part &&
      part.type === 'text' &&
      'text' in part &&
      typeof part.text === 'string' &&
      part.text.trim()
    ) {
      text = part.text;
    }
  }
  return { text: text || entry.content || '', needsApproval };
}

/** How a turn stands in the saved history: answered, over without one, or still running. */
function turnOutcome(
  history: readonly ChatHistoryEntry[],
  turnId: string
): ChatAnswer | 'ended' | 'running' {
  const rows = history.flatMap((entry) => {
    const row = { role: entry.message_type, metadata: entry.metadata };
    return chatTurnIdOf(row) === turnId ? [entry] : [];
  });
  for (const { metadata } of rows) {
    if (
      metadata &&
      typeof metadata === 'object' &&
      'turnState' in metadata &&
      (metadata.turnState === 'cancelled' || metadata.turnState === 'failed')
    ) {
      return 'ended';
    }
  }
  const answer = rows.find((entry) => entry.message_type === 'assistant');
  return answer ? readAnswer(answer) : 'running';
}

async function showChatAnswer(
  turn: AwaitedChatTurn,
  answer: ChatAnswer,
  startedEpoch: number
): Promise<void> {
  await whenPreferencesHydrated();
  const prefs = useAppPreferencesStore.getState();
  if (!prefs.notificationsEnabled || !(await hasNotificationPermission())) {
    dropAwaitedChatTurn(turn.turnId);
    return;
  }
  // A background run with the app closed has not set up i18n yet.
  await ensureI18nInitialized(prefs.languagePreference);
  await ensureChatAnswersChannel();
  if ((await currentServerId()) !== turn.serverId) return;
  // Opened meanwhile: the answer is in the chat.
  if (AppState.currentState === 'active') return;
  if (awaitedChatTurnsEpoch() !== startedEpoch) return;
  // Dropping it claims it, so the two places that look never both show it.
  if (!dropAwaitedChatTurn(turn.turnId)) return;
  const title = answer.needsApproval
    ? i18n.t('notifications.chatAnswer.approvalTitle', {
        defaultValue: 'Sparky needs your OK',
      })
    : i18n.t('notifications.chatAnswer.title', {
        defaultValue: 'Sparky has answered',
      });
  const body = answer.needsApproval
    ? i18n.t('notifications.chatAnswer.approvalBody', {
        defaultValue: 'Open the chat to say yes or no.',
      })
    : chatAnswerPreview(answer.text) ||
      i18n.t('notifications.chatAnswer.body', {
        defaultValue: 'Open the chat to read the answer.',
      });
  const identifier = `chat_answer_${turn.turnId}`;
  try {
    await Notifications.scheduleNotificationAsync({
      identifier,
      content: {
        title,
        body,
        sound: true,
        data: {
          kind: CHAT_ANSWER_KIND,
          turnId: turn.turnId,
          coachId: turn.coachId,
          serverId: turn.serverId,
        },
      },
      trigger:
        Platform.OS === 'android'
          ? { channelId: CHAT_ANSWERS_CHANNEL_ID }
          : null,
    });
  } catch (error) {
    if (awaitedChatTurnsEpoch() === startedEpoch) restoreAwaitedChatTurn(turn);
    throw error;
  }
  if (awaitedChatTurnsEpoch() !== startedEpoch) {
    await dismissDeliveredNotification(identifier);
  }
}

/**
 * Looks a turn up in the saved chat and tells about its answer. True when the
 * turn is over, false while it is still running. Throws when the server cannot
 * be read; the turn is then still awaited.
 */
export async function notifyIfChatAnswered(
  turn: AwaitedChatTurn,
  config: ServerConfig,
  signal?: AbortSignal
): Promise<boolean> {
  const startedEpoch = awaitedChatTurnsEpoch();
  const history = await loadChatHistory(config, signal, turn.coachId);
  if (signal?.aborted || awaitedChatTurnsEpoch() !== startedEpoch) return true;
  const outcome = turnOutcome(history, turn.turnId);
  if (outcome === 'running') return false;
  if (outcome === 'ended') dropAwaitedChatTurn(turn.turnId);
  else await showChatAnswer(turn, outcome, startedEpoch);
  return true;
}

/**
 * For the background sync: answers that took longer than the time iOS gave
 * the app after it was left. Does nothing while the app is in front, and never
 * throws: what fails is looked at again in the next run.
 */
export async function notifyAwaitedChatAnswers(): Promise<void> {
  try {
    if (AppState.currentState === 'active') return;
    await loadAwaitedChatTurns();
    if (awaitedChatTurns().length === 0) return;
    const config = await currentServerConfig();
    if (!config) return;
    for (const turn of awaitedChatTurns()) {
      if (turn.serverId === config.id) await notifyIfChatAnswered(turn, config);
    }
  } catch (error) {
    addLog(
      `Chat answer check failed: ${error instanceof Error ? error.message : String(error)}`,
      'WARNING'
    );
  }
}
