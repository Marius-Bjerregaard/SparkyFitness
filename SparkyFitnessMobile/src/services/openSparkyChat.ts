import { navigationRef } from '../components/ActiveWorkoutBar';
import { whenNavigationReady } from '../hooks/useQuickActions';

/**
 * Opens the chat in the given thread. Null is the main Sparky chat, which is on
 * the start page.
 */
export function openSparkyChat(coachId: string | null): void {
  whenNavigationReady(() => {
    if (coachId) navigationRef.navigate('Chat', { coachId });
    else navigationRef.navigate('Tabs', { screen: 'Today' });
  });
}
