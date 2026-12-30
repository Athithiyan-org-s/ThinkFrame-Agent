'use client';

import { createContext, useContext } from 'react';

export type ThemeMode = 'light' | 'dark' | 'system';

type AccountContextValue = {
  actor?: string;
  userEmail: string;
  themeMode: ThemeMode;
  applyTheme: (mode: ThemeMode) => void;
  hydrated: boolean;
};

export const AccountContext = createContext<AccountContextValue | null>(null);

export function useAccountSettings() {
  const account = useContext(AccountContext);
  if (!account)
    throw new Error('Account settings require the authenticated shell.');
  return account;
}
