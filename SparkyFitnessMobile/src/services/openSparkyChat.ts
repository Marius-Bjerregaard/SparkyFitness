import { navigationRef } from '../components/ActiveWorkoutBar';
import { whenNavigationReady } from '../hooks/useQuickActions';

/** Opens the chat in the given thread; null is the main Sparky chat. */
export function openSparkyChat(coachId: string | null): void {
  whenNavigationReady(() => navigationRef.navigate('Chat', { coachId }));
}
