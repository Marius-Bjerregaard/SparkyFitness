import type { TFunction } from 'i18next';

/**
 * Explains the `error` code a failed provider login puts in the address.
 * Returns null when there is none. An unknown code gets a general message:
 * anyone can write a link with their own text in it, so it is never shown.
 */
export function oidcLoginErrorMessage(
  search: string,
  t: TFunction
): string | null {
  const code = new URLSearchParams(search).get('error');
  if (!code) return null;
  switch (code.replaceAll(' ', '_')) {
    case 'account_not_linked':
      return t(
        'auth.oidcErrors.accountNotLinked',
        'This login is not linked to your SparkyFitness account. Your login provider may not have confirmed your email address. Sign in another way, or ask your administrator for help.'
      );
    case 'signup_disabled':
      return t(
        'auth.oidcErrors.signupDisabled',
        'There is no SparkyFitness account for this login, and new accounts are turned off. Ask your administrator for help.'
      );
    case 'email_not_verified':
      return t(
        'auth.oidcErrors.emailNotVerified',
        'This account cannot use this login until its email address is verified. Verify the address first, then try again.'
      );
    case 'access_denied':
      return t(
        'auth.oidcErrors.accessDenied',
        'The login was cancelled, or your login provider did not allow it.'
      );
    case 'invalid_state':
    case 'state_invalid':
    case 'state_mismatch':
    case 'state_not_found':
      return t(
        'auth.oidcErrors.expired',
        'The login took too long or was interrupted. Please try again.'
      );
    default:
      return t(
        'auth.oidcErrors.generic',
        'The login with your provider failed. Please try again, or ask your administrator to check the server log.'
      );
  }
}
