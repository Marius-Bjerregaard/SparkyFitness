import { loginWithOidc } from '../../src/services/api/authService';

const mockSso = jest.fn();
const mockGetSession = jest.fn();
jest.mock('better-auth/client', () => ({
  createAuthClient: () => ({
    signIn: { sso: mockSso },
    getSession: mockGetSession,
  }),
}));
jest.mock('@better-auth/expo/client', () => ({ expoClient: jest.fn() }));
jest.mock('@better-auth/sso/client', () => ({ ssoClient: jest.fn() }));
jest.mock('../../src/services/LogService', () => ({ addLog: jest.fn() }));

const signIn = () => loginWithOidc('https://sparky.example', 'provider');

describe('loginWithOidc failures', () => {
  beforeEach(() => {
    mockSso.mockReset().mockResolvedValue({ error: null });
    mockGetSession.mockReset();
  });

  it('marks a request that got no answer as unreachable', async () => {
    mockSso.mockRejectedValue(new TypeError('Network request failed'));
    await expect(signIn()).rejects.toMatchObject({
      name: 'LoginError',
      reason: 'unreachable',
    });
  });

  it('marks a closed browser as not finished', async () => {
    mockGetSession.mockResolvedValue({ data: null, error: null });
    await expect(signIn()).rejects.toMatchObject({ reason: 'notFinished' });
  });

  it('keeps the status when the server refuses', async () => {
    mockGetSession.mockResolvedValue({
      data: null,
      error: { status: 500, message: 'boom' },
    });
    await expect(signIn()).rejects.toMatchObject({ statusCode: 500 });
  });
});
