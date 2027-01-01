import { useCallback, useContext, useState } from 'react';
import { useTranslation } from 'react-i18next';
import {
  Pressable,
  ScrollView,
  Text,
  useWindowDimensions,
  View,
} from 'react-native';
import {
  useFocusEffect,
  type CompositeScreenProps,
} from '@react-navigation/native';
import type { BottomTabScreenProps } from '@react-navigation/bottom-tabs';
import type { NativeStackScreenProps } from '@react-navigation/native-stack';
import { useQueryClient } from '@tanstack/react-query';
import { BottomTabBarHeightContext } from 'react-native-bottom-tabs';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { useActiveWorkoutBarPadding } from '../components/ActiveWorkoutBar';
import Icon, { type IconName } from '../components/Icon';
import { ServerStatusView } from '../components/ServerGate';
import TodayNumbers from '../components/today/TodayNumbers';
import { useServerConnection } from '../hooks';
import {
  dailySummaryRootQueryKey,
  fastingRootQueryKey,
} from '../hooks/queryKeys';
import { useDailySummary } from '../hooks/useDailySummary';
import { useHeaderActionColors } from '../hooks/useHeaderActionColors';
import { useRefetchOnForeground } from '../hooks/useRefetchOnForeground';
import type { RootStackParamList, TabParamList } from '../types/navigation';
import { getTodayDate } from '../utils/dateUtils';
import { ChatPane } from './ChatScreen';

type TodayScreenProps = CompositeScreenProps<
  BottomTabScreenProps<TabParamList, 'Today'>,
  NativeStackScreenProps<RootStackParamList>
>;

function HeaderButton({
  icon,
  label,
  onPress,
}: {
  icon: IconName;
  label: string;
  onPress: () => void;
}) {
  const { defaultColor } = useHeaderActionColors();
  return (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={label}
      onPress={onPress}
      className="h-11 w-11 items-center justify-center active:opacity-60"
    >
      <Icon name={icon} size={22} color={defaultColor} />
    </Pressable>
  );
}

/**
 * The start screen: the day's numbers with the conversation with Sparky under
 * them. Settings open from here, as the tab bar has no room for them.
 */
export default function TodayScreen({ navigation }: TodayScreenProps) {
  const { t } = useTranslation();
  const insets = useSafeAreaInsets();
  const queryClient = useQueryClient();
  const { height, fontScale } = useWindowDimensions();
  const { status } = useServerConnection();
  // A dropped connection must not take the conversation and a half-written
  // message away, so once connected the chat stays until the server is removed.
  const [wasConnected, setWasConnected] = useState(false);
  if (status === 'connected' && !wasConnected) setWasConnected(true);
  if (status === 'notConfigured' && wasConnected) setWasConnected(false);
  const connected = status === 'connected' || wasConnected;
  // Only the native tab bar lies over the screen; the other one is below it.
  const tabBarHeight = useContext(BottomTabBarHeightContext) ?? 0;
  const workoutBarPadding = useActiveWorkoutBarPadding();

  const [coachId, setCoachId] = useState<string | null>(null);
  const [today, setToday] = useState(getTodayDate);
  const [returnCount, setReturnCount] = useState(0);
  const { summary } = useDailySummary({ date: today, enabled: connected });

  const refreshNumbers = useCallback(() => {
    void queryClient.invalidateQueries({ queryKey: dailySummaryRootQueryKey });
    void queryClient.invalidateQueries({ queryKey: fastingRootQueryKey });
  }, [queryClient]);

  const comeBack = useCallback(() => {
    setToday(getTodayDate());
    setReturnCount((count) => count + 1);
  }, []);
  useFocusEffect(comeBack);
  useRefetchOnForeground(
    useCallback(() => {
      comeBack();
      refreshNumbers();
    }, [comeBack, refreshNumbers])
  );

  const header = (
    <View
      className="border-b border-border-subtle bg-background px-4 pb-3"
      style={{ paddingTop: insets.top }}
    >
      <View className="-mr-2 flex-row items-center">
        <Text
          accessibilityRole="header"
          className="flex-1 text-2xl font-bold text-text-primary"
        >
          {t('navigation.today', { defaultValue: 'Today' })}
        </Text>
        {connected && (
          <HeaderButton
            icon="chart-bar"
            label={t('today.allNumbers', { defaultValue: 'All numbers' })}
            onPress={() => navigation.navigate('Reports')}
          />
        )}
        <HeaderButton
          icon="settings"
          label={t('navigation.settings', { defaultValue: 'Settings' })}
          onPress={() => navigation.navigate('Settings')}
        />
      </View>
      {connected && (
        // With very large text the numbers scroll, so the chat keeps its room.
        <ScrollView
          style={{
            flexGrow: 0,
            maxHeight: fontScale > 1.3 ? height / 4 : undefined,
          }}
          scrollEnabled={fontScale > 1.3}
        >
          <TodayNumbers
            summary={summary}
            onPressFast={() => navigation.navigate('FastingDetail')}
          />
        </ScrollView>
      )}
    </View>
  );

  if (!connected) {
    return (
      <View
        className="flex-1 bg-background"
        style={{ paddingBottom: tabBarHeight }}
      >
        {header}
        <ServerStatusView />
      </View>
    );
  }

  return (
    <ChatPane
      coachId={coachId}
      onSelectCoach={setCoachId}
      onOpenAiSettings={() => navigation.navigate('AiSettings')}
      header={header}
      bottomInset={tabBarHeight + workoutBarPadding}
      autoFocusReady={false}
      returnCount={returnCount}
      onTurnFinished={refreshNumbers}
    />
  );
}
