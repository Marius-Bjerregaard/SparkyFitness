import AsyncStorage from '@react-native-async-storage/async-storage';
import * as Notifications from 'expo-notifications';
import { AppState, type AppStateStatus } from 'react-native';
import * as sharedModule from '@workspace/shared';
import {
  beginBackgroundTime,
  endBackgroundTime,
} from '../../modules/background-time';
import * as i18nModule from '../../src/localization/i18n';
import {
  loadChatHistory,
  type ChatHistoryEntry,
} from '../../src/services/api/chatApi';
import * as notificationsModule from '../../src/services/notifications';
import { useAppPreferencesStore } from '../../src/stores/appPreferencesStore';

type Tracker = typeof import('../../src/services/chatAnswerTracker');
type Service =
  typeof import('../../src/services/chatAnswerNotificationService');
type Watcher = typeof import('../../src/services/chatAnswerWatcher');

const mockFetch = jest.fn();
const mockServer = jest.fn();
jest.mock('expo/fetch', () => ({
  fetch: (...args: unknown[]) => mockFetch(...args),
}));
jest.mock('../../modules/background-time', () => ({
  beginBackgroundTime: jest.fn(),
  endBackgroundTime: jest.fn(),
}));
jest.mock('../../src/services/LogService', () => ({ addLog: jest.fn() }));
jest.mock('../../src/services/api/chatApi', () => ({
  loadChatHistory: jest.fn(),
}));
jest.mock('../../src/services/api/apiClient', () => ({
  normalizeUrl: (url: string) => url,
}));
jest.mock('../../src/services/api/authService', () => ({
  getAuthHeaders: () => ({ Authorization: 'Bearer token' }),
}));
jest.mock('../../src/services/storage', () => ({
  proxyHeadersToRecord: () => ({}),
}));
jest.mock('../../src/services/notificationServerScope', () => ({
  currentServerConfig: () => mockServer(),
  currentServerId: async () => (await mockServer())?.id ?? null,
}));

const mockHistory = jest.mocked(loadChatHistory);
const mockSchedule = Notifications.scheduleNotificationAsync as jest.Mock;
const mockGetPermissions = Notifications.getPermissionsAsync as jest.Mock;
const mockRequestPermissions =
  Notifications.requestPermissionsAsync as jest.Mock;
const mockPresented = Notifications.getPresentedNotificationsAsync as jest.Mock;
const mockDismiss = Notifications.dismissNotificationAsync as jest.Mock;

const SERVER = { id: 'srv-1', url: 'https://sparky.example', proxyHeaders: [] };
const TURN = '11111111-1111-4111-8111-111111111111';
const OTHER_TURN = '22222222-2222-4222-8222-222222222222';

const prompt = (turnId = TURN, state?: string): ChatHistoryEntry => ({
  id: 'u',
  message_type: 'user',
  content: 'How was my week?',
  metadata: { turnId, ...(state && { turnState: state }) },
  created_at: '',
});
const answer = (
  parts: unknown = [
    { type: 'text', text: 'Let me look.' },
    { type: 'tool-sparky_get_goals', state: 'output-available' },
    { type: 'text', text: 'You trained **three** times.' },
  ],
  turnId = TURN
): ChatHistoryEntry => ({
  id: 'a',
  message_type: 'assistant',
  content: 'Let me look. You trained **three** times.',
  parts,
  metadata: { turnId },
  created_at: '',
});
/** A running turn's stream; `close` is the server ending it. */
function openStream() {
  let close!: () => void;
  const closed = new Promise<{ done: true }>((resolve) => {
    close = () => resolve({ done: true });
  });
  mockFetch.mockResolvedValue({
    ok: true,
    body: { getReader: () => ({ read: () => closed }) },
  });
  return () => close();
}

let tracker: Tracker;
let service: Service;
let watcher: Watcher;
let stopWatcher: () => void = () => {};
let listeners: ((state: AppStateStatus) => void)[] = [];

function setAppState(state: AppStateStatus) {
  AppState.currentState = state;
  for (const listener of listeners) listener(state);
}
const flush = async () => {
  for (let i = 0; i < 40; i += 1) await Promise.resolve();
};

/** The app started (again): module state is gone, the phone's storage is not. */
function startApp() {
  stopWatcher();
  listeners = [];
  jest.isolateModules(() => {
    // The mocks and the stores stay the ones this file holds.
    jest.doMock('@react-native-async-storage/async-storage', () => ({
      __esModule: true,
      default: AsyncStorage,
    }));
    jest.doMock('../../src/localization/i18n', () => i18nModule);
    jest.doMock('../../src/services/notifications', () => notificationsModule);
    jest.doMock('@workspace/shared', () => sharedModule);
    jest.doMock('expo-notifications', () => Notifications);
    jest.doMock('../../src/stores/appPreferencesStore', () => ({
      useAppPreferencesStore,
      whenPreferencesHydrated: async () => {},
    }));
    jest.doMock('react-native', () => ({
      AppState,
      Platform: { OS: 'ios' },
    }));
    jest.doMock('../../src/services/api/chatApi', () => ({ loadChatHistory }));
    jest.doMock('../../modules/background-time', () => ({
      beginBackgroundTime,
      endBackgroundTime,
    }));
    tracker = require('../../src/services/chatAnswerTracker');
    service = require('../../src/services/chatAnswerNotificationService');
    watcher = require('../../src/services/chatAnswerWatcher');
  });
  stopWatcher = watcher.initChatAnswerWatcher();
}

beforeAll(async () => {
  await i18nModule.initializeI18n('en');
});

beforeEach(async () => {
  jest.useFakeTimers({ doNotFake: ['setImmediate', 'nextTick'] });
  jest.clearAllMocks();
  await AsyncStorage.clear();
  jest
    .spyOn(AppState, 'addEventListener')
    .mockImplementation((_event, listener) => {
      listeners.push(listener as (state: AppStateStatus) => void);
      return { remove: jest.fn() } as never;
    });
  AppState.currentState = 'active';
  mockServer.mockResolvedValue(SERVER);
  mockHistory.mockReset().mockResolvedValue([prompt()]);
  mockFetch.mockReset().mockResolvedValue({ ok: false, body: null });
  mockSchedule.mockReset().mockResolvedValue('id');
  mockPresented.mockResolvedValue([]);
  mockGetPermissions.mockResolvedValue({ status: 'granted' });
  useAppPreferencesStore.setState({ notificationsEnabled: true });
  startApp();
  await flush();
});

afterEach(() => {
  stopWatcher();
  jest.useRealTimers();
  jest.restoreAllMocks();
});

describe('leaving the app while Sparky answers', () => {
  it('tells about the answer once, and gives the background time back', async () => {
    const close = openStream();
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    await flush();
    setAppState('inactive');
    expect(beginBackgroundTime).toHaveBeenCalled();
    setAppState('background');
    await flush();
    expect(mockFetch.mock.calls[0][0]).toBe(
      `https://sparky.example/api/chat/turns/${TURN}/stream`
    );
    expect(mockSchedule).not.toHaveBeenCalled();
    expect(endBackgroundTime).not.toHaveBeenCalled();

    mockHistory.mockResolvedValue([prompt(), answer()]);
    close();
    await flush();
    expect(mockSchedule).toHaveBeenCalledTimes(1);
    expect(mockSchedule).toHaveBeenCalledWith({
      identifier: `chat_answer_${TURN}`,
      content: {
        title: 'Sparky has answered',
        body: 'You trained three times.',
        sound: true,
        data: {
          kind: 'chat-answer',
          turnId: TURN,
          coachId: null,
          serverId: 'srv-1',
        },
      },
      trigger: null,
    });
    expect(endBackgroundTime).toHaveBeenCalledTimes(1);

    await service.notifyAwaitedChatAnswers();
    setAppState('active');
    setAppState('background');
    await flush();
    expect(mockSchedule).toHaveBeenCalledTimes(1);
  });

  it('says so when Sparky waits for an OK', async () => {
    mockHistory.mockResolvedValue([
      prompt(),
      answer([
        { type: 'text', text: 'I will log it.' },
        { type: 'tool-sparky_manage_food', state: 'approval-requested' },
      ]),
    ]);
    tracker.awaitChatAnswer(TURN, 'srv-1', 'c1');
    setAppState('background');
    await flush();
    expect(mockHistory).toHaveBeenCalledWith(SERVER, expect.anything(), 'c1');
    expect(mockSchedule.mock.calls[0][0].content).toMatchObject({
      title: 'Sparky needs your OK',
      body: 'Open the chat to say yes or no.',
      data: { coachId: 'c1' },
    });
  });

  it('keeps looking while the message is not on the server yet', async () => {
    mockHistory.mockResolvedValueOnce([]);
    mockHistory.mockRejectedValueOnce(new Error('offline'));
    mockHistory.mockResolvedValue([prompt(), answer()]);
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    setAppState('background');
    await flush();
    for (let i = 0; i < 2; i += 1) {
      expect(mockSchedule).not.toHaveBeenCalled();
      jest.advanceTimersByTime(2000);
      await flush();
    }
    expect(mockSchedule).toHaveBeenCalledTimes(1);
  });

  it('asks for no background time when nothing is awaited', async () => {
    setAppState('inactive');
    setAppState('background');
    await flush();
    expect(beginBackgroundTime).not.toHaveBeenCalled();
    expect(mockHistory).not.toHaveBeenCalled();
  });

  it.each(['failed', 'cancelled'])(
    'says nothing about a turn that was %s',
    async (state) => {
      mockHistory.mockResolvedValue([prompt(TURN, state)]);
      tracker.awaitChatAnswer(TURN, 'srv-1', null);
      setAppState('background');
      await flush();
      expect(mockSchedule).not.toHaveBeenCalled();
      expect(tracker.awaitedChatTurns()).toEqual([]);
      expect(endBackgroundTime).toHaveBeenCalled();
    }
  );

  it('says nothing when the app is opened before the answer is there', async () => {
    const close = openStream();
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    setAppState('background');
    await flush();
    setAppState('active');
    mockHistory.mockResolvedValue([prompt(), answer()]);
    close();
    await flush();
    expect(mockSchedule).not.toHaveBeenCalled();
    expect(endBackgroundTime).toHaveBeenCalled();
  });

  it('says nothing about an answer seen on the chat screen', async () => {
    mockHistory.mockResolvedValue([prompt(), answer()]);
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    tracker.chatAnswerArrived(TURN);
    setAppState('background');
    await flush();
    expect(mockSchedule).not.toHaveBeenCalled();
  });

  it('still tells when the chat screen got the answer in the background', async () => {
    const close = openStream();
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    setAppState('background');
    await flush();
    tracker.chatAnswerArrived(TURN);
    mockHistory.mockResolvedValue([prompt(), answer()]);
    close();
    await flush();
    expect(mockSchedule).toHaveBeenCalledTimes(1);
  });

  it('counts an answer that arrived in the background as seen once the app is opened', async () => {
    openStream();
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    setAppState('background');
    await flush();
    tracker.chatAnswerArrived(TURN);
    setAppState('active');
    expect(tracker.awaitedChatTurns()).toEqual([]);
  });

  it('says nothing after Stop', async () => {
    mockHistory.mockResolvedValue([prompt(), answer()]);
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    tracker.dropAwaitedChatTurn(TURN);
    setAppState('background');
    await flush();
    expect(mockSchedule).not.toHaveBeenCalled();
  });

  it('says nothing after the account changed, also while the answer was being read', async () => {
    let finishRead!: (history: ChatHistoryEntry[]) => void;
    mockHistory.mockReturnValue(
      new Promise((resolve) => {
        finishRead = resolve;
      })
    );
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    setAppState('background');
    await flush();
    expect(mockHistory).toHaveBeenCalled();
    await tracker.clearChatAnswersForAccountChange();
    finishRead([prompt(), answer()]);
    await flush();
    expect(mockSchedule).not.toHaveBeenCalled();
    expect(
      await AsyncStorage.getItem('@SparkyFitness/chatAnswersAwaited')
    ).toBe(null);
  });

  it('says nothing when another server is active', async () => {
    mockHistory.mockResolvedValue([prompt(), answer()]);
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    mockServer.mockResolvedValue({ ...SERVER, id: 'srv-2' });
    setAppState('background');
    await flush();
    await service.notifyAwaitedChatAnswers();
    expect(mockHistory).not.toHaveBeenCalled();
    expect(mockSchedule).not.toHaveBeenCalled();
  });

  it.each([
    ['notifications are off in the app', false, 'granted'],
    ['the system does not allow them', true, 'denied'],
  ])('says nothing when %s', async (_why, enabled, status) => {
    useAppPreferencesStore.setState({ notificationsEnabled: enabled });
    mockGetPermissions.mockResolvedValue({ status });
    mockHistory.mockResolvedValue([prompt(), answer()]);
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    setAppState('background');
    await flush();
    expect(mockSchedule).not.toHaveBeenCalled();
  });
});

describe('the background sync', () => {
  it('tells about an answer that took longer, also after the app was closed', async () => {
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    await flush();
    AppState.currentState = 'background';
    startApp();
    await service.notifyAwaitedChatAnswers();
    expect(mockSchedule).not.toHaveBeenCalled();

    mockHistory.mockResolvedValue([prompt(), answer()]);
    await service.notifyAwaitedChatAnswers();
    await service.notifyAwaitedChatAnswers();
    expect(mockSchedule).toHaveBeenCalledTimes(1);

    await flush();
    startApp();
    await service.notifyAwaitedChatAnswers();
    expect(mockSchedule).toHaveBeenCalledTimes(1);
  });

  it('does nothing while the app is in front', async () => {
    mockHistory.mockResolvedValue([prompt(), answer()]);
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    await service.notifyAwaitedChatAnswers();
    expect(mockHistory).not.toHaveBeenCalled();
  });

  it('tries again when the notification could not be shown', async () => {
    mockHistory.mockResolvedValue([prompt(), answer()]);
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    AppState.currentState = 'background';
    mockSchedule.mockRejectedValueOnce(new Error('busy'));
    await service.notifyAwaitedChatAnswers();
    await service.notifyAwaitedChatAnswers();
    expect(mockSchedule).toHaveBeenCalledTimes(2);
  });

  it('forgets a message after half a day', async () => {
    mockHistory.mockResolvedValue([prompt(), answer()]);
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    AppState.currentState = 'background';
    jest.setSystemTime(Date.now() + 13 * 60 * 60 * 1000);
    await service.notifyAwaitedChatAnswers();
    expect(mockHistory).not.toHaveBeenCalled();
  });

  it('leaves out an answer the chat was opened with', async () => {
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    await flush();
    startApp();
    await tracker.chatAnswersShown([
      { role: 'user', metadata: { turnId: OTHER_TURN } },
      { role: 'assistant', metadata: { turnId: TURN } },
    ]);
    expect(tracker.awaitedChatTurns()).toEqual([]);
  });

  it('waits only for the newest message of a thread', () => {
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    tracker.awaitChatAnswer(OTHER_TURN, 'srv-1', null);
    tracker.awaitChatAnswer(TURN, 'srv-1', 'c1');
    expect(
      tracker.awaitedChatTurns().map((turn) => [turn.turnId, turn.coachId])
    ).toEqual([
      [OTHER_TURN, null],
      [TURN, 'c1'],
    ]);
  });
});

it('clears its own notifications when the app is opened', async () => {
  mockPresented.mockResolvedValue([
    {
      request: {
        identifier: 'mine',
        content: { data: { kind: 'chat-answer' } },
      },
    },
    {
      request: { identifier: 'other', content: { data: { kind: 'fasting' } } },
    },
  ]);
  setAppState('background');
  setAppState('active');
  await flush();
  expect(mockDismiss.mock.calls).toEqual([['mine']]);
});

describe('permission', () => {
  it('is asked for once, after the first message', async () => {
    mockGetPermissions.mockResolvedValue({ status: 'undetermined' });
    await flush();
    expect(mockRequestPermissions).not.toHaveBeenCalled();
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    await flush();
    expect(mockRequestPermissions).toHaveBeenCalledTimes(1);
    startApp();
    tracker.awaitChatAnswer(OTHER_TURN, 'srv-1', null);
    await flush();
    expect(mockRequestPermissions).toHaveBeenCalledTimes(1);
  });

  it.each([
    ['already decided', true, 'denied'],
    ['notifications are off in the app', false, 'undetermined'],
  ])('is not asked for when %s', async (_why, enabled, status) => {
    useAppPreferencesStore.setState({ notificationsEnabled: enabled });
    mockGetPermissions.mockResolvedValue({ status });
    tracker.awaitChatAnswer(TURN, 'srv-1', null);
    await flush();
    expect(mockRequestPermissions).not.toHaveBeenCalled();
  });
});
