import { useTranslation } from 'react-i18next';
import { Pressable, Text, View } from 'react-native';
import Toast from 'react-native-toast-message';
import Switch from './ui/Switch';
import { FASTING_PRESETS } from '../constants/fasting';
import {
  useFastingPreferences,
  useUpdateFastingPreferences,
} from '../hooks/useFasting';
import { addLog } from '../services/LogService';
import type { FastingPreferencesUpdate } from '../types/fasting';

const FASTING_HOURS = [12, 14, 16, 18, 20] as const;

/** What the fasting settings call hours no preset has. */
const CUSTOM_PROTOCOL = 'Custom';

const protocolName = (hours: number) =>
  FASTING_PRESETS.find(
    (preset) =>
      preset.fastingHours === hours && preset.name.startsWith(`${hours}:`)
  )?.name ?? CUSTOM_PROTOCOL;

/**
 * On the fasting page: whether a fast starts by itself after every meal, and
 * how long a fast is. Both are saved at once.
 */
export default function FastingAutoCard({
  onOpenSettings,
}: {
  onOpenSettings: () => void;
}) {
  const { t } = useTranslation();
  const { data: preferences } = useFastingPreferences();
  const { mutate, isPending, variables } = useUpdateFastingPreferences();
  if (!preferences) return null;

  // Shows the choice while it is being saved.
  const shown = isPending ? { ...preferences, ...variables } : preferences;
  const hours = Number(shown.target_fasting_hours);
  const isPreset = FASTING_HOURS.some((preset) => preset === hours);

  const save = (updates: FastingPreferencesUpdate) =>
    mutate(updates, {
      onError: (error) => {
        addLog(`Failed to save fasting preferences: ${error}`, 'ERROR');
        Toast.show({
          type: 'error',
          text1: t('fastingSettings.saveFailed', {
            defaultValue: 'Failed to save fasting settings',
          }),
          text2: t('common.tryAgain', { defaultValue: 'Please try again.' }),
        });
      },
    });

  const chip = (
    key: string,
    label: string,
    selected: boolean,
    accessibilityLabel: string,
    onPress: () => void
  ) => (
    <Pressable
      key={key}
      accessibilityRole="button"
      accessibilityState={{ selected, disabled: isPending }}
      accessibilityLabel={accessibilityLabel}
      disabled={isPending}
      onPress={onPress}
      className={`min-h-11 items-center justify-center rounded-full border px-4 ${
        selected
          ? 'border-accent-fill bg-accent-fill'
          : 'border-border-subtle bg-raised'
      }`}
    >
      <Text
        className={`text-sm font-semibold ${selected ? 'text-white' : 'text-text-primary'}`}
      >
        {label}
      </Text>
    </Pressable>
  );

  return (
    <View
      testID="fasting-auto-card"
      className="mb-6 rounded-xl border border-border-subtle bg-surface p-4"
    >
      <View className="flex-row items-center gap-3">
        <View className="flex-1">
          <Text className="text-base font-semibold text-text-primary">
            {t('fastingDetail.auto.title', {
              defaultValue: 'Start automatically',
            })}
          </Text>
          <Text className="mt-0.5 text-sm text-text-secondary">
            {t('fastingDetail.auto.hint', {
              defaultValue:
                'The fast counts from your last meal and starts over when you eat again.',
            })}
          </Text>
        </View>
        <Switch
          value={shown.auto_calculate}
          disabled={isPending}
          onValueChange={(auto_calculate) => save({ auto_calculate })}
          accessibilityLabel={t('fastingDetail.auto.title', {
            defaultValue: 'Start automatically',
          })}
        />
      </View>
      <Text className="mb-2 mt-4 text-sm font-semibold text-text-primary">
        {t('fastingDetail.auto.length', { defaultValue: 'Fasting and eating' })}
      </Text>
      <View className="flex-row flex-wrap gap-2">
        {FASTING_HOURS.map((preset) =>
          chip(
            String(preset),
            `${preset}:${24 - preset}`,
            preset === hours,
            t('fastingDetail.auto.lengthOption', {
              defaultValue: 'Fast {{fast}} hours, eat within {{eat}} hours',
              fast: preset,
              eat: 24 - preset,
            }),
            () =>
              save({
                default_protocol: protocolName(preset),
                target_fasting_hours: preset,
                target_eating_hours: 24 - preset,
              })
          )
        )}
        {chip(
          'custom',
          isPreset
            ? t('fastingDetail.auto.other', { defaultValue: 'Other' })
            : t('fastingDetail.auto.hours', {
                defaultValue: '{{hours}} hours',
                hours,
              }),
          !isPreset,
          t('fastingDetail.auto.otherLength', {
            defaultValue: 'Choose another length',
          }),
          onOpenSettings
        )}
      </View>
    </View>
  );
}
