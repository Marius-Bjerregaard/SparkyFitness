import { AppState, type AppStateStatus } from 'react-native';
import { fetch as expoFetch } from 'expo/fetch';
import {
  beginBackgroundTime,
  endBackgroundTime,
} from '../../modules/background-time';
import { addLog } from './LogService';
import { normalizeUrl } from './api/apiClient';
import { getAuthHeaders } from './api/authService';
import { notifyIfChatAnswered } from './chatAnswerNotificationService';
import {
  appOpenedWithChatAnswers,
  awaitedChatTurns,
  loadAwaitedChatTurns,
  type AwaitedChatTurn,
} from './chatAnswerTracker';
import { currentServerConfig } from './notificationServerScope';
import { proxyHeadersToRecord, type ServerConfig } from './storage';

/** Longer than iOS lets the app run; the background sync takes over from there. */
const MAX_WATCH_MS = 60 * 1000;
const RETRY_DELAY_MS = 2000;
/**
 * No turn runs this long, so an older one is left to the background sync: one
 * that never reached the server must not keep the app awake on every exit.
 */
const MAX_WATCHED_TURN_AGE_MS = 15 * 60 * 1000;

function wait(signal: AbortSignal): Promise<void> {
  return new Promise((resolve) => {
    function done() {
      clearTimeout(timer);
      signal.removeEventListener('abort', done);
      resolve();
    }
    const timer = setTimeout(done, RETRY_DELAY_MS);
    signal.addEventListener('abort', done);
    if (signal.aborted) done();
  });
}

/**
 * Follows the running turn until the server closes it. Only the closing
 * matters: the answer itself is read from the saved chat afterwards. Any other
 * reply (not there yet, still starting, already over) returns at once.
 */
async function waitUntilTurnCloses(
  config: ServerConfig,
  turnId: string,
  signal: AbortSignal
): Promise<void> {
  const response = await expoFetch(
    `${normalizeUrl(config.url)}/api/chat/turns/${encodeURIComponent(turnId)}/stream`,
    {
      headers: {
        ...proxyHeadersToRecord(config.proxyHeaders),
        ...getAuthHeaders(config),
      },
      signal,
    }
  );
  const reader = response.ok ? response.body?.getReader() : undefined;
  if (!reader) return;
  while (!signal.aborted && !(await reader.read()).done);
}

async function watchTurn(
  turn: AwaitedChatTurn,
  config: ServerConfig,
  signal: AbortSignal
): Promise<void> {
  const startedAt = Date.now();
  while (!signal.aborted && Date.now() - startedAt < MAX_WATCH_MS) {
    try {
      await waitUntilTurnCloses(config, turn.turnId, signal);
      if (signal.aborted) return;
      if (await notifyIfChatAnswered(turn, config, signal)) return;
    } catch (error) {
      if (signal.aborted) return;
      addLog(
        `Waiting for a chat answer failed: ${error instanceof Error ? error.message : String(error)}`,
        'DEBUG'
      );
    }
    await wait(signal);
  }
}

function turnsToWatch(): AwaitedChatTurn[] {
  return awaitedChatTurns().filter(
    (turn) => Date.now() - turn.sentAt < MAX_WATCHED_TURN_AGE_MS
  );
}

let watch: AbortController | null = null;

async function watchAwaitedTurns(signal: AbortSignal): Promise<void> {
  const config = await currentServerConfig();
  if (!config || signal.aborted) return;
  await Promise.all(
    turnsToWatch()
      .filter((turn) => turn.serverId === config.id)
      .map((turn) => watchTurn(turn, config, signal))
  );
}

function onAppStateChange(state: AppStateStatus): void {
  if (state === 'active') {
    watch?.abort();
    watch = null;
    endBackgroundTime();
    appOpenedWithChatAnswers();
    return;
  }
  if (turnsToWatch().length === 0) return;
  // Asked for on the way out already: once the app is in the background, iOS
  // may suspend it before JavaScript gets to run.
  beginBackgroundTime();
  if (state !== 'background' || watch) return;
  const controller = new AbortController();
  watch = controller;
  void watchAwaitedTurns(controller.signal).finally(() => {
    if (watch !== controller) return;
    watch = null;
    endBackgroundTime();
  });
}

/**
 * When the app is left while Sparky is still answering, keeps it running for
 * the short while the system allows and shows a notification once the answer
 * is there. Returns the function that stops it.
 */
export function initChatAnswerWatcher(): () => void {
  void loadAwaitedChatTurns();
  if (AppState.currentState !== 'background') appOpenedWithChatAnswers();
  const subscription = AppState.addEventListener('change', onAppStateChange);
  return () => {
    subscription.remove();
    watch?.abort();
    watch = null;
    endBackgroundTime();
  };
}
