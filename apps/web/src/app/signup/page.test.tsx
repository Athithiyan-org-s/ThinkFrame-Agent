import { beforeEach, afterEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import { useSessionRoute } from '../auth-session-test-helper';
import userEvent from '@testing-library/user-event';

beforeEach(useSessionRoute);
afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

const { auth, createSupabaseServerClient } = vi.hoisted(() => {
  const auth = { signUp: vi.fn(), resend: vi.fn() };
  return { auth, createSupabaseServerClient: vi.fn(() => ({ auth })) };
});

vi.mock('@/server/supabase/server', () => ({ createSupabaseServerClient }));

import Signup from './page';

afterEach(() => {
  vi.clearAllMocks();
  window.history.replaceState({}, '', '/');
});

describe('signup form', () => {
  it('submits normalized identity and a verification callback URL', async () => {
    const user = userEvent.setup();
    window.history.replaceState(
      {},
      '',
      '/signup?next=%2Finvite%2Faccept%3Ftoken%3Dtest-token',
    );
    auth.signUp.mockResolvedValueOnce({ data: { session: null }, error: null });
    render(<Signup />);

    await user.type(screen.getByLabelText(/full name/i), 'Test Person');
    await user.type(
      screen.getByLabelText(/email/i),
      '  NEW.USER@EXAMPLE.TEST ',
    );
    await user.type(screen.getAllByLabelText(/password/i)[0], 'PassWord123!!');
    await user.type(
      screen.getByLabelText(/confirm password/i),
      'PassWord123!!',
    );
    await user.click(screen.getByRole('button', { name: 'Create account' }));

    await waitFor(() => expect(auth.signUp).toHaveBeenCalledTimes(1));
    expect(auth.signUp).toHaveBeenCalledWith(
      expect.objectContaining({
        email: 'new.user@example.test',
        password: 'PassWord123!!',
      }),
    );
    const callbackUrl = new URL(
      auth.signUp.mock.calls[0][0].options.emailRedirectTo,
    );
    const verifiedUrl = new URL(
      callbackUrl.searchParams.get('next')!,
      window.location.origin,
    );
    expect(callbackUrl.pathname).toBe('/auth/callback');
    expect(verifiedUrl.pathname).toBe('/auth/verified');
    expect(verifiedUrl.searchParams.get('next')).toBe(
      '/invite/accept?token=test-token',
    );
    expect(screen.getByRole('status').textContent).toMatch(/check your inbox/i);
  });

  it('prevents a mismatch before contacting Supabase', async () => {
    const user = userEvent.setup();
    render(<Signup />);

    await user.type(screen.getByLabelText(/full name/i), 'Test Person');
    await user.type(screen.getByLabelText(/email/i), 'new.user@example.test');
    await user.type(screen.getAllByLabelText(/password/i)[0], 'PassWord123!!');
    await user.type(
      screen.getByLabelText(/confirm password/i),
      'Different123!!',
    );
    await user.click(screen.getByRole('button', { name: 'Create account' }));

    expect(screen.getByRole('alert').textContent).toMatch(
      /passwords do not match/i,
    );
    expect(createSupabaseServerClient).not.toHaveBeenCalled();
  });

  it('offers verification resend after registration is submitted', async () => {
    const user = userEvent.setup();
    auth.signUp.mockResolvedValueOnce({ data: { session: null }, error: null });
    auth.resend.mockResolvedValueOnce({ error: null });
    render(<Signup />);

    await user.type(screen.getByLabelText(/full name/i), 'Test Person');
    await user.type(screen.getByLabelText(/email/i), 'new.user@example.test');
    await user.type(screen.getAllByLabelText(/password/i)[0], 'PassWord123!!');
    await user.type(
      screen.getByLabelText(/confirm password/i),
      'PassWord123!!',
    );
    await user.click(screen.getByRole('button', { name: 'Create account' }));
    await user.click(
      await screen.findByRole('button', { name: /resend verification email/i }),
    );

    const resendOptions = auth.resend.mock.calls[0][0];
    const callbackUrl = new URL(resendOptions.options.emailRedirectTo);
    const verifiedUrl = new URL(
      callbackUrl.searchParams.get('next')!,
      window.location.origin,
    );
    expect(resendOptions).toMatchObject({
      type: 'signup',
      email: 'new.user@example.test',
    });
    expect(verifiedUrl.searchParams.get('next')).toBe('/app');
    expect(screen.getByRole('status').textContent).toMatch(
      /new email was sent/i,
    );
  });
});
