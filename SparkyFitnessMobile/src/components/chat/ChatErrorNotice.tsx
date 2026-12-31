import React from 'react';
import { Pressable, Text, View } from 'react-native';
import { useTranslation } from 'react-i18next';
import { useCSSVariable } from 'uniwind';
import { ActionBarPrimitive, useAuiState } from '@assistant-ui/react-native';
import Icon from '../Icon';
import { describeChatError } from '../../utils/chatErrorMessage';

const BUTTON_CLASS =
  'min-h-11 justify-center rounded-lg border border-border-subtle bg-surface px-4 py-2';

/** The failed state of the message in context: why, and what to do about it. */
export default function ChatErrorNotice({
  canRetry,
  onOpenAiSettings,
}: {
  canRetry: boolean;
  onOpenAiSettings: () => void;
}) {
  const { t } = useTranslation();
  const [dangerIcon, dangerText] = useCSSVariable([
    '--color-icon-danger',
    '--color-text-danger-subtle',
  ]) as [string, string];
  const error = useAuiState((s) => {
    const status = s.message.status;
    return status?.type === 'incomplete' && status.reason === 'error'
      ? (status.error ?? '')
      : undefined;
  });
  if (error === undefined) return null;
  const { message, offerAiSettings } = describeChatError(error, t);
  return (
    <View
      testID="chat-error"
      className="mt-1.5 gap-2 rounded-xl bg-bg-danger-subtle px-3 py-2"
    >
      <View className="flex-row items-center gap-1.5">
        <Icon name="alert-circle" size={16} color={dangerIcon} />
        <Text
          selectable
          className="flex-1 text-sm"
          style={{ color: dangerText }}
        >
          {message}
        </Text>
      </View>
      {(canRetry || offerAiSettings) && (
        <View className="flex-row flex-wrap gap-2">
          {canRetry && (
            <ActionBarPrimitive.Reload accessibilityRole="button">
              <View className={BUTTON_CLASS}>
                <Text className="text-text-primary text-sm font-semibold">
                  {t('chat.retry', { defaultValue: 'Retry' })}
                </Text>
              </View>
            </ActionBarPrimitive.Reload>
          )}
          {offerAiSettings && (
            <Pressable
              accessibilityRole="button"
              onPress={onOpenAiSettings}
              className={`${BUTTON_CLASS} active:opacity-70`}
            >
              <Text className="text-text-primary text-sm font-semibold">
                {t('chat.openAiSettings', { defaultValue: 'AI settings' })}
              </Text>
            </Pressable>
          )}
        </View>
      )}
    </View>
  );
}
