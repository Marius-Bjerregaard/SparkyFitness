import type { ComponentProps, ReactNode } from 'react';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { act, fireEvent, render } from '@testing-library/react-native';
import TodayScreen from '../../src/screens/TodayScreen';
import type { FastingLog } from '../../src/types/fasting';

type PaneProps = {
  header: ReactNode;
  returnCount: number;
  onTurnFinished: () => void;
};
let mockPane: PaneProps | undefined;
jest.mock('../../src/screens/ChatScreen', () => ({
  ChatPane: (props: PaneProps) => {
    const { View } = jest.requireActual('react-native');
    mockPane = props;
    return <View testID="chat">{props.header}</View>;
  },
}));

let mockStatus = 'connected';
jest.mock('../../src/hooks', () => ({
  useServerConnection: () => ({ status: mockStatus }),
}));
jest.mock('../../src/components/ServerGate', () => ({
  ServerStatusView: () => {
    const { View } = jest.requireActual('react-native');
    return <View testID="server-status" />;
  },
}));
jest.mock('../../src/hooks/useDailySummary', () => ({
  useDailySummary: () => ({
    summary: {
      caloriesConsumed: 1560,
      calorieGoal: 2000,
      protein: { consumed: 126.4, goal: 120 },
      waterConsumed: 900,
      waterGoal: 1900,
    },
  }),
}));
let mockFast: Partial<FastingLog> | null = null;
jest.mock('../../src/hooks/useFasting', () => ({
  useCurrentFast: () => ({ data: mockFast }),
}));
let mockFastingOn = true;
jest.mock('../../src/hooks/useMobileFeatures', () => ({
  useMobileFeatures: () => ({ isEnabled: () => mockFastingOn }),
}));
jest.mock('../../src/hooks/usePreferences', () => ({
  usePreferences: () => ({ preferences: { time_format: 'HH:mm' } }),
}));
jest.mock('../../src/components/ActiveWorkoutBar', () => ({
  useActiveWorkoutBarPadding: () => 0,
}));
let mockForeground: () => void = () => {};
jest.mock('../../src/hooks/useRefetchOnForeground', () => ({
  useRefetchOnForeground: (refetch: () => void) => {
    mockForeground = refetch;
  },
}));
jest.mock('@react-navigation/native', () => {
  const { useEffect } = jest.requireActual('react');
  return {
    ...jest.requireActual('@react-navigation/native'),
    useFocusEffect: (effect: () => void) => useEffect(effect, [effect]),
  };
});
jest.mock('react-native-bottom-tabs', () => {
  const { createContext } = jest.requireActual('react');
  return { BottomTabBarHeightContext: createContext(undefined) };
});

describe('TodayScreen', () => {
  const navigate = jest.fn();
  const client = new QueryClient();
  const screen = () => (
    <QueryClientProvider client={client}>
      <TodayScreen
        {...({
          navigation: { navigate },
          route: { key: 'today', name: 'Today' },
        } as unknown as ComponentProps<typeof TodayScreen>)}
      />
    </QueryClientProvider>
  );

  beforeEach(() => {
    jest.clearAllMocks();
    mockStatus = 'connected';
    mockFast = null;
    mockFastingOn = true;
  });

  it('shows the numbers of the day above the conversation', () => {
    const view = render(screen());
    expect(view.getByTestId('chat')).toBeTruthy();
    expect(view.getByLabelText('Calories: 1,560 / 2,000 kcal')).toBeTruthy();
    expect(view.getByLabelText('Protein: 126 / 120 g')).toBeTruthy();
    expect(view.getByLabelText('Water: 0.9 / 1.9 l')).toBeTruthy();
  });

  it('opens the settings and all numbers', () => {
    const view = render(screen());
    fireEvent.press(view.getByLabelText('Settings'));
    fireEvent.press(view.getByLabelText('All numbers'));
    expect(navigate.mock.calls).toEqual([['Settings'], ['Reports']]);
  });

  it('shows a running fast, which opens the fasting page', () => {
    mockFast = {
      status: 'ACTIVE',
      start_time: new Date(Date.now() - 200 * 60_000).toISOString(),
      target_end_time: new Date(Date.now() + 600 * 60_000).toISOString(),
    };
    const view = render(screen());
    expect(view.getByText(/^Fasting for 3h 20m\. Goal at \d\d:\d\d\.$/));
    fireEvent.press(view.getByTestId('today-fast'));
    expect(navigate).toHaveBeenCalledWith('FastingDetail');

    mockFastingOn = false;
    view.rerender(screen());
    expect(view.queryByTestId('today-fast')).toBeNull();
  });

  it('reads the day again after an answer, and the chat on coming back', () => {
    const invalidate = jest.spyOn(client, 'invalidateQueries');
    render(screen());
    act(() => mockPane!.onTurnFinished());
    expect(invalidate.mock.calls.map(([filter]) => filter?.queryKey)).toEqual([
      ['dailySummary'],
      ['fasting'],
    ]);
    const before = mockPane!.returnCount;
    act(() => mockForeground());
    expect(mockPane!.returnCount).toBe(before + 1);
  });

  it('keeps the conversation when the connection drops', () => {
    const view = render(screen());
    mockStatus = 'unreachable';
    view.rerender(screen());
    expect(view.getByTestId('chat')).toBeTruthy();
    mockStatus = 'notConfigured';
    view.rerender(screen());
    expect(view.queryByTestId('chat')).toBeNull();
    expect(view.getByTestId('server-status')).toBeTruthy();
    expect(view.getByLabelText('Settings')).toBeTruthy();
  });
});
