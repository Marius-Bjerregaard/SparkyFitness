import { act, render } from '@testing-library/react';
import { chatApprovalResponsesReady } from '@workspace/shared';
import SparkyChatInterface from '@/pages/Chat/SparkyChatInterface';

const mockMarkRead = jest.fn();
let mockCoachId: string | null = 'coach-1';
let mockUserId = 'me';
let mockHistory: { data?: unknown[]; isFetchedAfterMount: boolean };
const mockRefetch = jest.fn();
const mockToast = jest.fn();
const mockRefreshDiary = jest.fn();
const mockImport = jest.fn();
const mockStop = jest.fn();
const mockTurn = { sent: false, onReload: jest.fn() };
const mockUseChatTurn = jest.fn();
const mockUseChatRuntime = jest.fn();
const mockThread = jest.fn();

jest.mock('@workspace/shared', () => ({
  chatApprovalResponsesReady: jest.fn(),
  savedChatMessageMetadata: () => undefined,
}));
jest.mock('@assistant-ui/react-ai-sdk', () => ({
  useChatRuntime: (options: unknown) => {
    mockUseChatRuntime(options);
    return mockRuntime;
  },
}));
const mockRuntime = { thread: { importExternalState: mockImport } };
jest.mock('@/utils/chatTurnTransport', () => ({
  ChatTurnTransport: jest.fn(),
}));
jest.mock('@/hooks/AI/useChatTurn', () => ({
  useChatTurn: (...args: unknown[]) => {
    mockUseChatTurn(...args);
    return { turn: mockTurn, stop: mockStop };
  },
}));
jest.mock('@/components/thread', () => ({
  Thread: (props: unknown) => {
    mockThread(props);
    return null;
  },
}));
jest.mock('@/components/ai/FoodAssistantState', () => ({
  FoodAssistantState: () => null,
}));
jest.mock('@/utils/imageResize', () => ({ resizeImageBase64: jest.fn() }));
jest.mock('@/utils/chatConversationId', () => ({
  getChatConversationId: jest.fn(),
}));
jest.mock('@/lib/utils', () => ({ formatDateToYYYYMMDD: () => '2026-12-28' }));
jest.mock('@/hooks/use-toast', () => ({
  useToast: () => ({ toast: mockToast }),
}));
jest.mock('@/hooks/useAuth', () => ({
  useAuth: () => ({ user: { id: 'me' } }),
}));
jest.mock('@/hooks/useInvalidateKeys', () => ({
  useChatInvalidation: () => jest.fn(),
  useDiaryInvalidation: () => mockRefreshDiary,
}));
jest.mock('@/hooks/AI/useAIServiceSettings', () => ({
  useActiveAIService: () => ({ data: null, isLoading: false }),
}));
jest.mock('@/hooks/AI/useSparkyChat', () => ({
  useChatPreferencesQuery: () => ({ data: undefined, isLoading: false }),
  useChatHistoryQuery: () => ({ ...mockHistory, refetch: mockRefetch }),
}));
jest.mock('@/hooks/Coaches/useCoaches', () => ({
  useCoachesAvailable: () => true,
  useMarkCoachThreadRead: () => ({ mutate: mockMarkRead }),
}));
jest.mock('@/contexts/ChatToolCategoriesContext', () => ({
  useChatToolCategories: () => ({
    getSelected: jest.fn(),
    setActiveService: jest.fn(),
    hasCustomSelection: false,
  }),
}));
jest.mock('@/contexts/ChatbotVisibilityContext', () => ({
  useChatbotVisibility: () => ({ activeCoachId: mockCoachId }),
}));
jest.mock('@/contexts/ActiveUserContext', () => ({
  useActiveUser: () => ({ activeUserId: mockUserId }),
}));
jest.mock('@tanstack/react-query', () => ({
  useQueryClient: () => ({ invalidateQueries: jest.fn() }),
}));

const message = (id: string) => ({ id, content: 'Hi', isUser: false });

describe('SparkyChatInterface marking a coach thread read', () => {
  beforeEach(() => {
    mockMarkRead.mockClear();
    mockCoachId = 'coach-1';
    mockHistory = {
      data: [message('m1'), message('m2')],
      isFetchedAfterMount: true,
    };
  });

  it('waits for the messages, then marks up to the newest one', () => {
    mockHistory = { data: undefined, isFetchedAfterMount: false };
    const view = render(<SparkyChatInterface />);
    expect(mockMarkRead).not.toHaveBeenCalled();

    mockHistory = {
      data: [message('m1'), message('m2')],
      isFetchedAfterMount: true,
    };
    view.rerender(<SparkyChatInterface />);
    expect(mockMarkRead).toHaveBeenCalledTimes(1);
    expect(mockMarkRead).toHaveBeenCalledWith({
      coachId: 'coach-1',
      upToMessageId: 'm2',
    });
  });

  it('leaves a message unread that a refetch brings in behind the open thread', () => {
    const view = render(<SparkyChatInterface />);
    mockHistory = {
      data: [message('m1'), message('m2'), message('m3')],
      isFetchedAfterMount: true,
    };
    view.rerender(<SparkyChatInterface />);
    expect(mockMarkRead).toHaveBeenCalledTimes(1);
  });

  it('marks nothing when loading failed or in the Sparky chat', () => {
    mockHistory = { data: undefined, isFetchedAfterMount: true };
    render(<SparkyChatInterface />);
    mockCoachId = null;
    mockHistory = { data: [message('m1')], isFetchedAfterMount: true };
    render(<SparkyChatInterface />);
    expect(mockMarkRead).not.toHaveBeenCalled();
  });
});

describe('SparkyChatInterface and the turn being answered', () => {
  beforeEach(() => {
    jest.clearAllMocks();
    mockUserId = 'me';
    mockCoachId = null;
    mockTurn.sent = false;
    mockHistory = { data: [message('m1')], isFetchedAfterMount: true };
  });
  const runtimeOptions = () => mockUseChatRuntime.mock.lastCall?.[0];

  it('waits for a history read since it was opened, whatever is cached', () => {
    mockHistory = { data: [message('old')], isFetchedAfterMount: false };
    const view = render(<SparkyChatInterface />);
    expect(mockUseChatTurn).not.toHaveBeenCalled();

    mockHistory = { data: [message('new')], isFetchedAfterMount: true };
    view.rerender(<SparkyChatInterface />);
    expect(mockUseChatTurn.mock.lastCall?.[0]).toMatchObject([{ id: 'new' }]);
  });

  it('gives Stop its own way to the server and keeps approvals automatic', () => {
    render(<SparkyChatInterface />);
    expect(mockThread.mock.lastCall?.[0].onStop).toBe(mockStop);
    expect(runtimeOptions().sendAutomaticallyWhen).toBe(
      chatApprovalResponsesReady
    );
  });

  it('refreshes the diary when a turn ends, here or after closing', () => {
    render(<SparkyChatInterface />);
    act(() => runtimeOptions().onFinish());
    expect(mockRefreshDiary).toHaveBeenCalledTimes(1);
    act(() => mockUseChatTurn.mock.lastCall?.[1]());
    expect(mockRefreshDiary).toHaveBeenCalledTimes(2);
  });

  it('shows the saved answer in place', async () => {
    mockRefetch.mockResolvedValue({ data: [message('m1'), message('m2')] });
    render(<SparkyChatInterface />);
    await act(() => mockTurn.onReload.mock.lastCall?.[0]());
    expect(mockRefetch).toHaveBeenCalledWith({ throwOnError: true });
    expect(mockImport).toHaveBeenCalledWith({
      headId: 'm2',
      messages: [
        { parentId: null, message: expect.objectContaining({ id: 'm1' }) },
        { parentId: 'm1', message: expect.objectContaining({ id: 'm2' }) },
      ],
    });
  });

  it('toasts an error for a message sent here, not for one found failed', () => {
    render(<SparkyChatInterface />);
    act(() => runtimeOptions().onError(new Error('Timed out')));
    expect(mockToast).not.toHaveBeenCalled();
    mockTurn.sent = true;
    act(() => runtimeOptions().onError(new Error('Timed out')));
    expect(mockToast).toHaveBeenCalledWith(
      expect.objectContaining({ description: 'Timed out' })
    );
  });

  it('starts over for another coach or another person', () => {
    const view = render(<SparkyChatInterface />);
    const openedWith = () =>
      mockUseChatTurn.mock.lastCall?.[0].map((m: { id: string }) => m.id);
    mockHistory = { data: [message('coach')], isFetchedAfterMount: true };
    view.rerender(<SparkyChatInterface />);
    expect(openedWith()).toEqual(['m1']);
    mockCoachId = 'coach-1';
    view.rerender(<SparkyChatInterface />);
    expect(openedWith()).toEqual(['coach']);
    mockHistory = { data: [message('theirs')], isFetchedAfterMount: true };
    mockUserId = 'family-member';
    view.rerender(<SparkyChatInterface />);
    expect(openedWith()).toEqual(['theirs']);
  });
});
