import * as Notifications from 'expo-notifications';
import { initChatAnswerNotificationResponses } from '../../src/services/chatAnswerNotificationHandler';
import { addNotificationResponseListener } from '../../src/services/notifications';
import { navigationRef } from '../../src/components/ActiveWorkoutBar';

jest.mock('../../src/services/notifications', () => ({
  CHAT_ANSWER_KIND: 'chat-answer',
  addNotificationResponseListener: jest.fn(),
}));
jest.mock('../../src/services/notificationServerScope', () => ({
  ...jest.requireActual('../../src/services/notificationServerScope'),
  currentServerId: async () => 'srv-1',
}));
jest.mock('../../src/components/ActiveWorkoutBar', () => ({
  navigationRef: { navigate: jest.fn() },
}));
jest.mock('../../src/hooks/useQuickActions', () => ({
  whenNavigationReady: (run: () => void) => run(),
}));

const mockAddListener = addNotificationResponseListener as jest.Mock;
const mockNavigate = navigationRef.navigate as unknown as jest.Mock;
const mockGetLast = Notifications.getLastNotificationResponse as jest.Mock;
const mockClearLast = Notifications.clearLastNotificationResponse as jest.Mock;

let nextId = 0;
const tap = (data: Record<string, unknown>) => ({
  actionIdentifier: Notifications.DEFAULT_ACTION_IDENTIFIER,
  notification: {
    date: 1000,
    request: { identifier: `n-${nextId++}`, content: { data } },
  },
});
const flush = () => new Promise((resolve) => setImmediate(resolve));

beforeEach(() => {
  jest.clearAllMocks();
  mockAddListener.mockReturnValue({ remove: jest.fn() });
  mockGetLast.mockReturnValue(null);
});

it('opens the thread the answer is in', async () => {
  initChatAnswerNotificationResponses();
  const listener = mockAddListener.mock.calls[0][0];
  listener(tap({ kind: 'chat-answer', coachId: null, serverId: 'srv-1' }));
  listener(tap({ kind: 'chat-answer', coachId: 'c1', serverId: 'srv-1' }));
  await flush();
  expect(mockNavigate.mock.calls).toEqual([
    ['Tabs', { screen: 'Today' }],
    ['Chat', { coachId: 'c1' }],
  ]);
});

it('ignores other notifications and answers from another server', async () => {
  initChatAnswerNotificationResponses();
  const listener = mockAddListener.mock.calls[0][0];
  listener(tap({ kind: 'coach-message', coachId: 'c1' }));
  listener(tap({ kind: 'chat-answer', coachId: null, serverId: 'srv-2' }));
  await flush();
  expect(mockNavigate).not.toHaveBeenCalled();
});

it('opens once for the tap that launched the app', async () => {
  const launch = tap({ kind: 'chat-answer', coachId: null, serverId: 'srv-1' });
  mockGetLast.mockReturnValue(launch);
  initChatAnswerNotificationResponses();
  mockAddListener.mock.calls[0][0](launch);
  await flush();
  expect(mockNavigate).toHaveBeenCalledTimes(1);
  expect(mockClearLast).toHaveBeenCalledTimes(1);
});
