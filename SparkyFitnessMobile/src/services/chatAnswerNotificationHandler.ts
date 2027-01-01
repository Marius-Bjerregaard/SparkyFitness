import * as Notifications from 'expo-notifications';

import {
  CHAT_ANSWER_KIND,
  addNotificationResponseListener,
} from './notifications';
import {
  belongsToOtherServer,
  currentServerId,
} from './notificationServerScope';
import { openSparkyChat } from './openSparkyChat';

// On Android the launch tap can arrive through both the listener and
// getLastNotificationResponse(); remember the last one so it opens once.
let lastHandledKey: string | null = null;

async function openChatIfTapped(
  response: Notifications.NotificationResponse
): Promise<boolean> {
  const data = response.notification.request.content.data;
  if (
    response.actionIdentifier !== Notifications.DEFAULT_ACTION_IDENTIFIER ||
    data?.kind !== CHAT_ANSWER_KIND
  ) {
    return false;
  }
  const key = `${response.notification.request.identifier}:${response.notification.date}`;
  if (key === lastHandledKey) return true;
  lastHandledKey = key;
  // An answer from another saved server is not in this server's chat.
  const serverId = typeof data.serverId === 'string' ? data.serverId : null;
  if (belongsToOtherServer(serverId, await currentServerId())) return true;
  openSparkyChat(typeof data.coachId === 'string' ? data.coachId : null);
  return true;
}

/**
 * Opens the chat when the notification about an answer is tapped, including
 * the tap that launched the app. Returns an unsubscribe function.
 */
export function initChatAnswerNotificationResponses(): () => void {
  const subscription = addNotificationResponseListener((response) => {
    void openChatIfTapped(response);
  });

  const last = Notifications.getLastNotificationResponse();
  if (last) {
    void openChatIfTapped(last).then((handled) => {
      if (handled) Notifications.clearLastNotificationResponse();
    });
  }
  return () => subscription.remove();
}
