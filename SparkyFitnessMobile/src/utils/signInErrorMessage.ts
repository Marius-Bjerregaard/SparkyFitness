import type { TFunction } from 'i18next';
import { LoginError } from '../services/api/authErrors';

/** What to tell someone whose SSO or passkey sign-in gave no session. */
export function browserSignInErrorMessage(err: unknown, t: TFunction): string {
  if (err instanceof LoginError) {
    if (err.reason === 'notFinished') {
      return t('auth.errors.browserNotFinished', {
        defaultValue:
          'The sign-in was not finished in the browser. Try again. If this keeps happening, check that your account has access at your login provider.',
      });
    }
    if (err.reason === 'unreachable') {
      return t('auth.errors.connectionRetry', {
        defaultValue: 'Could not connect to server. Please try again.',
      });
    }
    if (err.statusCode === 429) {
      return t('auth.errors.tooManyAttempts', {
        defaultValue: 'Too many attempts. Please wait a moment and try again.',
      });
    }
    if (err.statusCode) {
      return t('auth.errors.browserRefused', {
        defaultValue:
          'Your server refused the sign-in (error {{status}}). Its log says why; the login provider may be set up wrong or offline.',
        status: err.statusCode,
      });
    }
  }
  return t('auth.errors.generic', {
    defaultValue: 'Authentication failed. Please try again.',
  });
}
