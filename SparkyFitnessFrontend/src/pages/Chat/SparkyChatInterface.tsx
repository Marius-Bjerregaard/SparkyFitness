import {
  chatApprovalResponsesReady,
  savedChatMessageMetadata,
} from '@workspace/shared';
import { formatDateToYYYYMMDD } from '@/lib/utils';
import { useActiveAIService } from '@/hooks/AI/useAIServiceSettings';
import { useAuth } from '@/hooks/useAuth';
import {
  useChatInvalidation,
  useDiaryInvalidation,
} from '@/hooks/useInvalidateKeys';
import {
  useChatPreferencesQuery,
  useChatHistoryQuery,
} from '@/hooks/AI/useSparkyChat';
import { useChatTurn } from '@/hooks/AI/useChatTurn';
import { useChatRuntime } from '@assistant-ui/react-ai-sdk';
import { Thread } from '@/components/thread';
import { useToast } from '@/hooks/use-toast';
import { useChatToolCategories } from '@/contexts/ChatToolCategoriesContext';
import { useCallback, useEffect, useState } from 'react';
import { useChatbotVisibility } from '@/contexts/ChatbotVisibilityContext';
import {
  useCoachesAvailable,
  useMarkCoachThreadRead,
} from '@/hooks/Coaches/useCoaches';
import { useActiveUser } from '@/contexts/ActiveUserContext';
import { useQueryClient } from '@tanstack/react-query';
import { FoodAssistantState } from '@/components/ai/FoodAssistantState';

import { MessagePart, ImagePart } from '@/types/Chatbot_types';
import { type UIMessage } from 'ai';
import { resizeImageBase64 } from '@/utils/imageResize';
import { getChatConversationId } from '@/utils/chatConversationId';
import { ChatTurnTransport } from '@/utils/chatTurnTransport';

import { useTranslation } from 'react-i18next';

interface SavedMessage {
  id: string;
  content: string;
  isUser: boolean;
  timestamp?: Date | string | null;
  parts?: MessagePart[];
  metadata?: unknown;
}

// Map database message history to ai@6.x UIMessage format (requires `parts` + `attachments`)
const toUIMessages = (history: SavedMessage[]) =>
  history.map((msg, i) => {
    // Prioritize structured 'parts' from database if available
    const parts: MessagePart[] =
      msg.parts && Array.isArray(msg.parts)
        ? msg.parts
        : [{ type: 'text' as const, text: msg.content }];

    // Reconstruct attachments for messages that have image parts so that assistant-ui can render them
    const attachments = msg.isUser
      ? parts
          .filter((part): part is ImagePart => part.type === 'image')
          .map((part, partIdx: number) => ({
            id: `${msg.id || `history-${i}`}-attachment-${partIdx}`,
            name: `attachment-${partIdx}.png`,
            type: 'image' as const,
            contentType: 'image/png',
            content: [part],
          }))
      : undefined;

    return {
      id: msg.id || `history-${i}`,
      role: msg.isUser ? ('user' as const) : ('assistant' as const),
      content: msg.content,
      parts,
      metadata: savedChatMessageMetadata(
        msg.metadata,
        msg.id,
        msg.timestamp ?? null
      ),
      attachments,
    };
  }) as unknown as UIMessage[];

interface SparkyChatInnerProps {
  activeAIServiceSetting: {
    id: string;
    chat_tool_profile?: 'full' | 'core' | null;
  } | null;
  onClearChat?: () => void;
  /** The coach whose thread this is; null is the main Sparky chat. */
  coachId: string | null;
  /** No AI provider: coach messages can be read but not answered. */
  readOnly: boolean;
  history: SavedMessage[];
  /** Reads the history again. Rejects when it can't be read. */
  loadHistory: () => Promise<SavedMessage[]>;
}

const SparkyChatInner = ({
  activeAIServiceSetting,
  history,
  loadHistory,
  onClearChat,
  coachId,
  readOnly,
}: SparkyChatInnerProps) => {
  const { t } = useTranslation();
  const invalidateDiary = useDiaryInvalidation();
  const invalidateChat = useChatInvalidation();
  const queryClient = useQueryClient();
  const userDate = formatDateToYYYYMMDD(new Date());
  const { toast } = useToast();
  const { activeUserId } = useActiveUser();

  // Runtime tool-category selection, scoped to the active service and prefilled
  // from its full/core profile. getSelected() is stable and reads the latest
  // value, so the runtime's prepareSendMessagesRequest closure (created once)
  // always sends the current selection without being recreated.
  const { getSelected, setActiveService, hasCustomSelection } =
    useChatToolCategories();

  // A coach's thread is read up to the newest message it mounted with. One
  // that arrives later is not on screen and stays unread.
  const { mutate: markThreadRead } = useMarkCoachThreadRead();
  const [newestShownId] = useState(() => history.at(-1)?.id);
  useEffect(() => {
    if (coachId && newestShownId) {
      markThreadRead({ coachId, upToMessageId: newestShownId });
    }
  }, [coachId, newestShownId, markThreadRead]);

  useEffect(() => {
    setActiveService(
      activeAIServiceSetting?.id,
      activeAIServiceSetting?.chat_tool_profile
    );
  }, [
    activeAIServiceSetting?.id,
    activeAIServiceSetting?.chat_tool_profile,
    setActiveService,
  ]);

  const settle = useCallback(() => {
    // Invalidate queries to refresh diary nutrition and check-ins in real-time
    invalidateDiary();
    invalidateChat();
    void queryClient.invalidateQueries({ queryKey: ['foodAssistant'] });
  }, [invalidateDiary, invalidateChat, queryClient]);

  const showError = useCallback(
    (description: string) =>
      toast({
        title: t('chat.sparkyChatInterface.chatError', 'Chat Error'),
        description,
        variant: 'destructive',
      }),
    [t, toast]
  );

  const [initialMessages] = useState(() => toUIMessages(history));
  const { turn, stop } = useChatTurn(
    initialMessages,
    settle,
    useCallback(
      () => showError(t('chat.sparkyChatInterface.stopFailed')),
      [showError, t]
    )
  );

  const runtime = useChatRuntime({
    joinStrategy: 'none',
    sendAutomaticallyWhen: chatApprovalResponsesReady,
    transport: new ChatTurnTransport({
      turn,
      texts: {
        notSent: t('chat.sparkyChatInterface.notSent'),
        unreachable: t('chat.sparkyChatInterface.unreachable'),
      },
      api: '/api/chat/stream',
      body: {
        approvals: true,
        service_config_id: activeAIServiceSetting?.id,
        user_date: userDate,
        // A coach's thread talks to that coach; the server limits its tools.
        coachId: coachId ?? undefined,
      },
      prepareSendMessagesRequest: async (options: {
        id: string;
        messages: UIMessage[];
        requestMetadata: unknown;
        body: Record<string, unknown> | undefined;
        credentials: RequestCredentials | undefined;
        headers: HeadersInit | undefined;
        api: string;
      }) => {
        // Deep copy/map messages to avoid in-place mutation and process in parallel
        const processedMessages = await Promise.all(
          options.messages.map(async (message) => {
            if (message.role === 'user' && message.parts) {
              const processedParts = await Promise.all(
                message.parts.map(async (part) => {
                  if (
                    part.type === 'file' &&
                    part.mediaType?.startsWith('image/') &&
                    part.url?.startsWith('data:image/')
                  ) {
                    const resizedUrl = await resizeImageBase64(part.url);
                    return { ...part, url: resizedUrl };
                  }
                  return part;
                })
              );
              return { ...message, parts: processedParts };
            }
            return message;
          })
        );

        return {
          body: {
            ...options.body,
            // Latest runtime tool-category selection (stable getter so the
            // closure never sends a stale set). Empty => server falls back to
            // the service's profile default.
            toolCategories:
              hasCustomSelection && !coachId ? getSelected() : undefined,
            // Stable per-conversation ID. The server pins providers that need
            // session affinity (OpenCode Go) to it.
            conversationId: await getChatConversationId(
              coachId
                ? `${activeUserId ?? ''}:${coachId}`
                : (activeUserId ?? '')
            ),
            messages: processedMessages,
          },
        };
      },
    }),
    messages: initialMessages,
    onFinish: settle,
    onError: (error) => {
      // A turn that failed while the chat was closed shows its error under the
      // message. A toast as well would come back each time the chat is opened.
      if (!turn.sent) return;
      showError(
        error.message ||
          t(
            'chat.sparkyChatInterface.failedToProcessMessagePlease',
            'Failed to process message. Please check your AI service settings.'
          )
      );
    },
  });

  // An answer that was saved while nobody was connected comes from the history.
  // Replaced in place: a remount would drop a half-written message.
  useEffect(() => {
    turn.onReload(async () => {
      const messages = toUIMessages(await loadHistory());
      runtime.thread.importExternalState({
        headId: messages.at(-1)?.id ?? null,
        messages: messages.map((message, i) => ({
          parentId: messages[i - 1]?.id ?? null,
          message,
        })),
      });
    });
  }, [turn, runtime, loadHistory]);

  return (
    <div className="flex flex-col h-full bg-background">
      <FoodAssistantState
        onResume={(taskId) =>
          runtime.thread.append({
            role: 'user',
            content: [
              {
                type: 'text',
                text: `Continue my saved food task ${taskId}. Read its latest checkpoint before proceeding.`,
              },
            ],
          })
        }
      />
      <div className="flex-1 overflow-hidden py-4">
        <Thread
          runtime={runtime}
          onClearChat={onClearChat}
          readOnly={readOnly}
          onStop={stop}
        />
      </div>
    </div>
  );
};

const SparkyChatInterface = ({ onClearChat }: { onClearChat?: () => void }) => {
  const { user } = useAuth();
  const { activeUserId } = useActiveUser();
  const { activeCoachId } = useChatbotVisibility();
  const coachesAvailable = useCoachesAvailable();
  const coachId = coachesAvailable ? activeCoachId : null;
  const { data: activeAIServiceSetting, isLoading: isActiveServiceLoading } =
    useActiveAIService(!!user);
  const { data: preferences, isLoading: isPrefsLoading } =
    useChatPreferencesQuery();
  const {
    data: history,
    isFetchedAfterMount: isHistoryFresh,
    refetch,
  } = useChatHistoryQuery(
    preferences?.auto_clear_history || 'never',
    !!user,
    coachId
  );

  const loadHistory = useCallback(
    async () => (await refetch({ throwOnError: true })).data ?? [],
    [refetch]
  );

  // The thread takes its messages when it mounts, so a cached history won't do:
  // it can lack a message sent, or an answer finished, since it was read.
  if (isActiveServiceLoading || isPrefsLoading || (user && !isHistoryFresh)) {
    return (
      <div className="flex h-full items-center justify-center p-8">
        <div className="animate-spin rounded-full h-8 w-8 border-b-2 border-primary" />
      </div>
    );
  }

  return (
    <SparkyChatInner
      key={`${activeUserId ?? ''}:${coachId ?? ''}`}
      coachId={coachId}
      readOnly={!activeAIServiceSetting}
      activeAIServiceSetting={activeAIServiceSetting || null}
      history={history || []}
      loadHistory={loadHistory}
      onClearChat={onClearChat}
    />
  );
};

export default SparkyChatInterface;
