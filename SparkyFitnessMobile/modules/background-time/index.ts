import { requireOptionalNativeModule } from 'expo';
import { Platform } from 'react-native';

interface BackgroundTimeNativeModule {
  begin(): void;
  end(): void;
}

function loadBackgroundTime(): BackgroundTimeNativeModule | null {
  if (Platform.OS !== 'ios') return null;
  // Missing in a build from before this module and in tests with no native
  // runtime; the app is then suspended as soon as iOS likes.
  try {
    return requireOptionalNativeModule<BackgroundTimeNativeModule>(
      'BackgroundTime'
    );
  } catch {
    return null;
  }
}

const BackgroundTimeModule = loadBackgroundTime();

/**
 * Asks iOS to keep the app running for a short while (about 30 seconds) after
 * it leaves the screen. Asking again while it is granted does nothing. No-op
 * without the native module.
 */
export function beginBackgroundTime(): void {
  try {
    BackgroundTimeModule?.begin();
  } catch {
    // The background sync looks again later.
  }
}

/** Gives the time back. iOS expects that as soon as the work is done. */
export function endBackgroundTime(): void {
  try {
    BackgroundTimeModule?.end();
  } catch {
    // The native side ends it itself when the time is up.
  }
}
