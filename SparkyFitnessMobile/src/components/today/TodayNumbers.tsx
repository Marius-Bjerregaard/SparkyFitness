import { useTranslation } from 'react-i18next';
import { Pressable, Text, useWindowDimensions, View } from 'react-native';
import { useCSSVariable } from 'uniwind';
import Icon from '../Icon';
import { useCurrentFast } from '../../hooks/useFasting';
import { useEnergyUnit } from '../../hooks/useEnergyUnit';
import { useFastingTimer } from '../../hooks/useFastingTimer';
import { useMobileFeatures } from '../../hooks/useMobileFeatures';
import { usePreferences } from '../../hooks/usePreferences';
import { formatLocalizedNumber } from '../../localization';
import type { DailySummary } from '../../types/dailySummary';
import { energyUnitLabel, formatEnergyNumber } from '../../utils/energyUnit';
import { formatTime } from '../../utils/fasting';

/** From this text size the numbers stand under each other. */
const STACKED_FONT_SCALE = 1.6;

const oneDecimal = (value: number) =>
  formatLocalizedNumber(value, {
    minimumFractionDigits: 1,
    maximumFractionDigits: 1,
  });

/** One number of the day. Going past a goal only fills the bar. */
function Metric({
  label,
  value,
  goal,
  progress,
  stacked,
}: {
  label: string;
  value: string;
  goal: string;
  progress: number;
  stacked: boolean;
}) {
  return (
    <View
      accessible
      accessibilityLabel={`${label}: ${value}${goal}`}
      className={stacked ? undefined : 'flex-1'}
    >
      <Text className="text-xs text-text-secondary">{label}</Text>
      <Text
        numberOfLines={1}
        adjustsFontSizeToFit
        minimumFontScale={0.7}
        className="text-xs text-text-secondary"
        style={{ fontVariant: ['tabular-nums'] }}
      >
        <Text className="text-xl font-semibold text-text-primary">{value}</Text>
        {goal}
      </Text>
      <View className="mt-1 h-1.5 overflow-hidden rounded-full bg-progress-track">
        <View
          className="h-full rounded-full bg-accent-primary"
          style={{ width: `${Math.min(1, Math.max(0, progress)) * 100}%` }}
        />
      </View>
    </View>
  );
}

function FastLine({ onPress }: { onPress: () => void }) {
  const { t } = useTranslation();
  const { preferences } = usePreferences();
  const { data: fast } = useCurrentFast();
  const isFasting = fast?.status === 'ACTIVE' && !fast.is_eating_window;
  const timer = useFastingTimer(
    fast?.start_time,
    fast?.target_end_time,
    isFasting
  );
  const iconColor = useCSSVariable('--color-text-secondary') as string;
  if (!fast || !isFasting) return null;

  const time = timer.elapsedLabel;
  const line =
    !timer.hasGoal || !fast.target_end_time
      ? t('today.fast.running', {
          defaultValue: 'Fasting for {{time}}',
          time,
        })
      : timer.remainingMs === 0
        ? t('today.fast.reached', {
            defaultValue: 'Fasting for {{time}}. You reached your goal.',
            time,
          })
        : t('today.fast.goal', {
            defaultValue: 'Fasting for {{time}}. Goal at {{goal}}.',
            time,
            goal: formatTime(fast.target_end_time, preferences?.time_format),
          });

  return (
    <Pressable
      testID="today-fast"
      accessibilityRole="button"
      onPress={onPress}
      hitSlop={8}
      className="mt-3 flex-row items-center gap-2 active:opacity-70"
    >
      <Icon name="timer" size={16} color={iconColor} />
      <Text className="flex-1 text-xs text-text-secondary">{line}</Text>
    </Pressable>
  );
}

/** Today in one calm line: calories, protein, water and a running fast. */
export default function TodayNumbers({
  summary,
  onPressFast,
}: {
  summary: DailySummary | undefined;
  onPressFast: () => void;
}) {
  const { t } = useTranslation();
  const energyUnit = useEnergyUnit();
  const fastingOn = useMobileFeatures().isEnabled('fasting');
  const stacked = useWindowDimensions().fontScale >= STACKED_FONT_SCALE;

  const part = (
    consumed: number | undefined,
    goal: number | undefined,
    format: (value: number) => string,
    unit: string
  ) => ({
    value: consumed === undefined ? '–' : format(consumed),
    goal: goal ? ` / ${format(goal)} ${unit}` : ` ${unit}`,
    progress: consumed && goal ? consumed / goal : 0,
    stacked,
  });
  const grams = (value: number) => formatLocalizedNumber(Math.round(value));
  const liters = (value: number) => oneDecimal(value / 1000);

  return (
    <View>
      <View className={stacked ? 'gap-3' : 'flex-row gap-5'}>
        <Metric
          label={t('today.calories', { defaultValue: 'Calories' })}
          {...part(
            summary?.caloriesConsumed,
            summary?.calorieGoal,
            (value) => formatEnergyNumber(value, energyUnit),
            energyUnitLabel(energyUnit, t)
          )}
        />
        <Metric
          label={t('today.protein', { defaultValue: 'Protein' })}
          {...part(
            summary?.protein.consumed,
            summary?.protein.goal,
            grams,
            'g'
          )}
        />
        <Metric
          label={t('today.water', { defaultValue: 'Water' })}
          {...part(summary?.waterConsumed, summary?.waterGoal, liters, 'l')}
        />
      </View>
      {fastingOn && <FastLine onPress={onPressFast} />}
    </View>
  );
}
