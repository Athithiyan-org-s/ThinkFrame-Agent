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
  const auth = {
    resetPasswordForEmail: vi.fn(),
    exchangeCodeForSession: vi.fn(),
    signOut: vi.fn(),
    updateUser: vi.fn(),
  };
  return { auth, createSupabaseServerClient: vi.fn(() => ({ auth })) };
});

vi.mock('@/server/supabase/server', () => ({ createSupabaseServerClient }));

const store = vi.hoisted(() => ({ get: vi.fn(), delete: vi.fn() }));
vi.mock('next/headers', () => ({ cookies: async () => store }));

import ForgotPassword from '../forgot-password/page';
import ResetPassword from '../reset-password/page';

afterEach(() => vi.clearAllMocks());

describe('password recovery request', () => {
  it('sends a recovery link to the in-app callback with a generic response', async () => {
    const user = userEvent.setup();
    auth.resetPasswordForEmail.mockResolvedValueOnce({ error: null });
    render(<ForgotPassword />);

    await user.type(screen.getByLabelText(/email/i), ' User@Example.Test ');
    await user.click(
      screen.getByRole('button', { name: /send recovery email/i }),
    );

    await waitFor(() =>
      expect(auth.resetPasswordForEmail).toHaveBeenCalledTimes(1),
    );
    expect(auth.resetPasswordForEmail).toHaveBeenCalledWith(
      'user@example.test',
      {
        redirectTo: `${window.location.origin}/auth/callback?next=%2Freset-password`,
      },
    );
    expect(screen.getByRole('status').textContent).toMatch(
      /if the account exists/i,
    );
  });
});

describe('password recovery completion', () => {
  it('does not update a password when the recovery session has expired', async () => {
    const user = userEvent.setup();
    store.get.mockReturnValueOnce(undefined);
    render(<ResetPassword />);

    await user.type(
      screen.getAllByLabelText(/password/i)[0],
      'NewPassword123!',
    );
    await user.type(
      screen.getByLabelText(/confirm password/i),
      'NewPassword123!',
    );
    await user.click(screen.getByRole('button', { name: /update password/i }));

    expect((await screen.findByRole('alert')).textContent).toMatch(
      /recovery session expired/i,
    );
    expect(auth.updateUser).not.toHaveBeenCalled();
  });

  it('updates the password only after an active recovery session is present', async () => {
    const user = userEvent.setup();
    store.get.mockReturnValueOnce({ value: 'reviewed-code' });
    auth.exchangeCodeForSession.mockResolvedValueOnce({
      data: { session: { access_token: 'synthetic' }, redirectType: 'recovery' },
    });
    auth.updateUser.mockResolvedValueOnce({ error: null });
    render(<ResetPassword />);

    await user.type(
      screen.getAllByLabelText(/password/i)[0],
      'NewPassword123!',
    );
    await user.type(
      screen.getByLabelText(/confirm password/i),
      'NewPassword123!',
    );
    await user.click(screen.getByRole('button', { name: /update password/i }));

    await waitFor(() =>
      expect(auth.updateUser).toHaveBeenCalledWith({
        password: 'NewPassword123!',
      }),
    );
    expect(store.delete).toHaveBeenCalledWith('thinkframe-recovery-code');
    expect(auth.exchangeCodeForSession).toHaveBeenCalledWith('reviewed-code');
    expect(auth.signOut).toHaveBeenCalledWith({ scope: 'local' });
    expect(screen.getByRole('status').textContent).toMatch(
      /password changed successfully/i,
    );
  });

  it('rejects mismatched passwords before creating a client', async () => {
    const user = userEvent.setup();
    render(<ResetPassword />);

    await user.type(
      screen.getAllByLabelText(/password/i)[0],
      'NewPassword123!',
    );
    await user.type(
      screen.getByLabelText(/confirm password/i),
      'OtherPassword123!',
    );
    await user.click(screen.getByRole('button', { name: /update password/i }));

    expect(screen.getByRole('alert').textContent).toMatch(
      /passwords do not match/i,
    );
    expect(createSupabaseServerClient).not.toHaveBeenCalled();
  });
});
