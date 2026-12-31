import { act, render, screen } from '@testing-library/react';
import '@testing-library/jest-dom';
import Auth from '@/pages/Auth/Auth';
import { initiateOidcLogin } from '@/api/Auth/auth';
import { useAuthSettings } from '@/hooks/Auth/useAuth';

const mockStartLogin = jest.fn();
const mockSso = jest.fn();

jest.mock('react-i18next', () =>
  jest.requireActual('@/tests/mocks/reactI18next')
);
jest.mock('react-router-dom', () => ({ useNavigate: () => jest.fn() }));
jest.mock('@tanstack/react-query', () => ({ useQueryClient: () => ({}) }));
jest.mock('@/contexts/PreferencesContext', () => ({
  usePreferences: () => ({ loggingLevel: 'ERROR' }),
}));
jest.mock('@/hooks/useAuth', () => ({
  useAuth: () => ({ signIn: jest.fn(), user: null, loading: false }),
}));
jest.mock('@/hooks/use-toast', () => ({ toast: jest.fn() }));
jest.mock('@/lib/auth-client', () => ({
  authClient: { signIn: { sso: (...args: unknown[]) => mockSso(...args) } },
  followOAuthRedirect: jest.fn(),
  followOAuthRedirectOrThrow: jest.fn(),
}));
jest.mock('@/hooks/Auth/useAuth', () => {
  const mutation = () => ({ mutateAsync: jest.fn(), isPending: false });
  return {
    mfaFactorsOptions: jest.fn(),
    useAuthSettings: jest.fn(),
    useInitiateOidcLoginMutation: () => ({ mutate: mockStartLogin }),
    useLoginUserMutation: mutation,
    useDemoLoginMutation: mutation,
    useRegisterUserMutation: mutation,
    useRequestMagicLinkMutation: mutation,
  };
});

function openLogin(address: string) {
  window.history.replaceState({}, '', address);
  jest.mocked(useAuthSettings).mockReturnValue({
    data: {
      email: { enabled: false },
      passkey: { enabled: false },
      magic_link: { enabled: false },
      oidc: {
        enabled: true,
        auto_redirect: true,
        providers: [{ id: 'pocket-id', display_name: 'Pocket ID' }],
      },
      signup_disabled: true,
    },
  } as unknown as ReturnType<typeof useAuthSettings>);
  render(<Auth />);
  act(() => jest.advanceTimersByTime(2000));
}

describe('a failed provider login', () => {
  beforeEach(() => {
    jest.useFakeTimers();
    jest.clearAllMocks();
  });
  afterEach(() => {
    jest.useRealTimers();
    window.history.replaceState({}, '', '/');
  });

  it('says why and does not start again by itself', () => {
    openLogin('/login?error=account_not_linked');
    expect(screen.getByText(/is not linked to your/)).toBeInTheDocument();
    expect(mockStartLogin).not.toHaveBeenCalled();
  });

  it.each([
    ['signup_disabled', /new accounts are turned off/],
    ['signup+disabled', /new accounts are turned off/],
    ['email_not_verified', /until its email address is verified/],
    ['access_denied', /login was cancelled/],
    ['invalid_state', /took too long/],
    ['state_mismatch', /took too long/],
    ['state_not_found', /took too long/],
    ['state_invalid', /took too long/],
  ])('explains %s', (code, text) => {
    openLogin(`/error?error=${code}`);
    expect(screen.getByText(text)).toBeInTheDocument();
    expect(mockStartLogin).not.toHaveBeenCalled();
  });

  it('never shows text from the address', () => {
    openLogin('/login?error=Call+555-1234&error_description=Call+555-1234');
    expect(screen.queryByText(/555-1234/)).not.toBeInTheDocument();
    expect(
      screen.getByText(/login with your provider failed/)
    ).toBeInTheDocument();
  });

  it('still redirects automatically without an error', () => {
    openLogin('/login');
    expect(mockStartLogin).toHaveBeenCalledTimes(1);
    expect(screen.queryByText('Authentication Failed')).not.toBeInTheDocument();
  });

  it('asks to come back to the login page', async () => {
    mockSso.mockResolvedValue({ error: null });
    await initiateOidcLogin({ providerId: 'pocket-id' });
    expect(mockSso.mock.calls[0][0]).toMatchObject({
      callbackURL: window.location.origin,
      errorCallbackURL: `${window.location.origin}/login`,
    });
  });

  it('keeps the signed address of an app that asked for access', async () => {
    window.history.replaceState({}, '', '/login?client_id=a&sig=b&error=old');
    mockSso.mockResolvedValue({ error: null });
    await initiateOidcLogin({ providerId: 'pocket-id' });
    expect(mockSso.mock.calls[0][0].errorCallbackURL).toBe(
      `${window.location.origin}/login?client_id=a&sig=b`
    );
  });

  it('reports a login that could not start', async () => {
    mockSso.mockResolvedValue({ error: { message: 'No such provider' } });
    await expect(
      initiateOidcLogin({ providerId: 'gone' })
    ).rejects.toMatchObject({ message: 'No such provider' });
  });
});
