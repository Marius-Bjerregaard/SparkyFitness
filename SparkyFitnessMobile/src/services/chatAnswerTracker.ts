import AsyncStorage from '@react-native-async-storage/async-storage';
import * as Notifications from 'expo-notifications';
import { AppState } from 'react-native';
import { chatTurnIdOf } from '@workspace/shared';
import {
  useAppPreferencesStore,
  whenPreferencesHydrated,
} from '../stores/appPreferencesStore';
import { addLog } from './LogService';
import {
  CHAT_ANSWER_KIND,
  dismissDeliveredNotification,
  getNotificationPermissionStatus,
  requestNotificationPermission,
} from './notifications';

const TURNS_KEY = '@SparkyFitness/chatAnswersAwaited';
const PERMISSION_ASKED_KEY = '@SparkyFitness/chatAnswerPermissionAsked';
/** An answer nobody was told about by then is old news. */
const MAX_TURN_AGE_MS = 12 * 60 * 60 * 1000;

/** A message sent to Sparky whose answer has not been seen yet. */
export interface AwaitedChatTurn {
  turnId: string;
  serverId: string;
  /** The coach whose thread it was sent in; null is the main Sparky chat. */
  coachId: string | null;
  sentAt: number;
}

// The phone's copy is for the next start of the app; while it runs, this list
// decides, so leaving the app needs no read first.
let turns: AwaitedChatTurn[] = [];
/** Turns dropped since the start, so reading the phone's copy never brings one back. */
const dropped = new Set<string>();
/** Turns whose answer came in on the chat screen while the app was away. */
const finishedWhileAway = new Set<string>();
let epoch = 0;
let loading: Promise<void> | null = null;
let saving: Promise<void> = Promise.resolve();

function isAwaitedChatTurn(value: unknown): value is AwaitedChatTurn {
  if (!value || typeof value !== 'object') return false;
  const turn = value as Partial<Record<keyof AwaitedChatTurn, unknown>>;
  return (
    typeof turn.turnId === 'string' &&
    typeof turn.serverId === 'string' &&
    (turn.coachId === null || typeof turn.coachId === 'string') &&
    typeof turn.sentAt === 'number'
  );
}

/** Reads the turns an earlier run of the app was waiting for. */
export function loadAwaitedChatTurns(): Promise<void> {
  loading ??= (async () => {
    const startedEpoch = epoch;
    try {
      const raw = await AsyncStorage.getItem(TURNS_KEY);
      const saved: unknown = raw ? JSON.parse(raw) : [];
      if (epoch !== startedEpoch || !Array.isArray(saved)) return;
      const earlier = saved
        .filter(isAwaitedChatTurn)
        .filter(
          (turn) =>
            !dropped.has(turn.turnId) &&
            !turns.some(
              (known) =>
                known.serverId === turn.serverId &&
                known.coachId === turn.coachId
            )
        );
      turns = [...earlier, ...turns];
      if (earlier.length < saved.length) void save();
    } catch {
      // A damaged copy starts over; at worst one notification is missing.
    }
  })();
  return loading;
}

function save(): Promise<void> {
  saving = saving.then(async () => {
    await loadAwaitedChatTurns();
    try {
      if (turns.length > 0) {
        await AsyncStorage.setItem(TURNS_KEY, JSON.stringify(turns));
      } else {
        await AsyncStorage.removeItem(TURNS_KEY);
      }
    } catch (error) {
      addLog(`Awaited chat answers could not be saved: ${error}`, 'WARNING');
    }
  });
  return saving;
}

/** Changes when the account does; work started before then must not notify. */
export function awaitedChatTurnsEpoch(): number {
  return epoch;
}

export function awaitedChatTurns(now = Date.now()): AwaitedChatTurn[] {
  return turns.filter((turn) => now - turn.sentAt < MAX_TURN_AGE_MS);
}

/**
 * Asks once, after a message was sent: that is when a notification about its
 * answer makes sense. Never again after that, whatever the reply was.
 */
async function askForPermissionOnce(): Promise<void> {
  try {
    await whenPreferencesHydrated();
    if (!useAppPreferencesStore.getState().notificationsEnabled) return;
    if (await AsyncStorage.getItem(PERMISSION_ASKED_KEY)) return;
    if ((await getNotificationPermissionStatus()) !== 'undetermined') return;
    if (AppState.currentState !== 'active') return;
    await AsyncStorage.setItem(PERMISSION_ASKED_KEY, '1');
    await requestNotificationPermission();
  } catch (error) {
    addLog(`Chat notification permission check failed: ${error}`, 'WARNING');
  }
}

/** A message was sent: its answer is worth a notification if the app is left. */
export function awaitChatAnswer(
  turnId: string,
  serverId: string,
  coachId: string | null
): void {
  // A thread has one running turn, so a new one replaces the last.
  turns = [
    ...turns.filter(
      (turn) => turn.serverId !== serverId || turn.coachId !== coachId
    ),
    { turnId, serverId, coachId, sentAt: Date.now() },
  ];
  void save();
  void askForPermissionOnce();
}

/** Stops waiting for a turn. False when nobody was waiting for it. */
export function dropAwaitedChatTurn(turnId: string): boolean {
  dropped.add(turnId);
  finishedWhileAway.delete(turnId);
  const before = turns.length;
  turns = turns.filter((turn) => turn.turnId !== turnId);
  if (turns.length === before) return false;
  void save();
  return true;
}

/** Puts a turn back when its notification could not be shown. */
export function restoreAwaitedChatTurn(turn: AwaitedChatTurn): void {
  dropped.delete(turn.turnId);
  turns = [...turns, turn];
  void save();
}

/**
 * The chat on screen has the whole answer. With the app in front it has been
 * seen; otherwise it still deserves its notification, until the app is opened.
 */
export function chatAnswerArrived(turnId: string | undefined): void {
  if (!turnId) return;
  if (AppState.currentState === 'background') finishedWhileAway.add(turnId);
  else dropAwaitedChatTurn(turnId);
}

/** The chat was opened with these messages, so their answers are seen too. */
export async function chatAnswersShown(
  messages: readonly { role: string; metadata?: unknown }[]
): Promise<void> {
  await loadAwaitedChatTurns();
  if (turns.length === 0) return;
  const answered = new Set(
    messages.filter((m) => m.role === 'assistant').map((m) => chatTurnIdOf(m))
  );
  for (const { turnId } of turns) {
    if (answered.has(turnId)) chatAnswerArrived(turnId);
  }
}

export async function dismissChatAnswerNotifications(): Promise<void> {
  try {
    const presented = await Notifications.getPresentedNotificationsAsync();
    await Promise.all(
      presented
        .filter((n) => n.request.content.data?.kind === CHAT_ANSWER_KIND)
        .map((n) => dismissDeliveredNotification(n.request.identifier))
    );
  } catch (error) {
    addLog(`Chat notifications could not be cleared: ${error}`, 'WARNING');
  }
}

/** The app is in front again: what arrived meanwhile is on screen. */
export function appOpenedWithChatAnswers(): void {
  for (const turnId of [...finishedWhileAway]) dropAwaitedChatTurn(turnId);
  void dismissChatAnswerNotifications();
}

/** Another account or server: nothing of the previous one may notify. */
export async function clearChatAnswersForAccountChange(): Promise<void> {
  epoch += 1;
  turns = [];
  finishedWhileAway.clear();
  await Promise.all([save(), dismissChatAnswerNotifications()]);
}
