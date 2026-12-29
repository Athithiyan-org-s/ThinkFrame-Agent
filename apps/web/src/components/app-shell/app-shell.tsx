'use client';

import Link from 'next/link';
import { BrandLink } from '@/components/brand/brand-link';
import { brand } from '@/lib/brand';
import { usePathname, useRouter } from 'next/navigation';
import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
} from 'react';
import {
  getBreadcrumbs,
  getRouteTitle,
  isNavigationActive,
  navigationGroups,
  navigationItems,
} from './routes';
import { ShellIcon } from './icons';
import { WorkspaceSelector } from './workspace-selector';
import { AccountContext, type ThemeMode } from './account-context';
const sidebarPreferenceKey = 'ai-platform-sidebar-collapsed';
type UserMenuProps = { email: string; close: () => void };

function initials(email: string) {
  return email.split('@')[0].slice(0, 2).toUpperCase() || 'U';
}

function UserMenu({ email, close }: UserMenuProps) {
  const firstItemRef = useRef<HTMLAnchorElement>(null);
  useEffect(() => {
    firstItemRef.current?.focus();
  }, []);
  return (
    <div
      className="account-menu"
      role="menu"
      aria-label="Account menu"
      onKeyDown={(event) => {
        if (event.key !== 'ArrowDown' && event.key !== 'ArrowUp') return;
        const items =
          event.currentTarget.querySelectorAll<HTMLElement>('[role=menuitem]');
        if (!items.length) return;
        event.preventDefault();
        const current = Array.from(items).indexOf(
          document.activeElement as HTMLElement,
        );
        const next =
          event.key === 'ArrowDown'
            ? (current + 1) % items.length
            : (current - 1 + items.length) % items.length;
        items[next].focus();
      }}
    >
      <div className="account-menu-user">
        <span className="account-avatar">{initials(email)}</span>
        <div>
          <strong>{email || 'Signed in'}</strong>
          <small>Authenticated account</small>
        </div>
      </div>
      <div className="account-menu-divider" />
      <Link
        ref={firstItemRef}
        role="menuitem"
        href="/app/profile"
        onClick={close}
      >
        <ShellIcon name="user" size={16} />
        Profile
      </Link>
      <Link role="menuitem" href="/app/workspaces" onClick={close}>
        <ShellIcon name="building" size={16} />
        Workspace management
      </Link>
      <Link role="menuitem" href="/app/account-settings" onClick={close}>
        <ShellIcon name="settings" size={16} />
        Account settings
      </Link>
      <div className="account-menu-divider" />
      <form action="/auth/signout" method="post">
        <button role="menuitem" type="submit" className="account-signout">
          Sign out
        </button>
      </form>
    </div>
  );
}

function Breadcrumbs({ pathname }: { pathname: string }) {
  const crumbs = getBreadcrumbs(pathname);
  return (
    <nav className="breadcrumbs" aria-label="Breadcrumb">
      {crumbs.map((crumb, index) => (
        <span className="breadcrumb-item" key={crumb.label + index}>
          {index > 0 && <ShellIcon name="chevron" size={13} />}
          {crumb.current ? (
            <span aria-current="page">{crumb.label}</span>
          ) : (
            <Link href={crumb.href}>{crumb.label}</Link>
          )}
        </span>
      ))}
    </nav>
  );
}

type Command = {
  id: string;
  label: string;
  detail: string;
  href?: string;
  action?: 'theme-light' | 'theme-dark' | 'theme-system';
};
const commands: Command[] = [
  ...navigationItems.map((item) => ({
    id: item.href,
    label: 'Go to ' + item.label,
    detail:
      item.availability === 'planned'
        ? item.label + ' · Planned'
        : item.label + ' · Available',
    href: item.href,
  })),
  {
    id: '/app/help',
    label: 'Go to Help & support',
    detail: 'Workspace guidance · Available',
    href: '/app/help',
  },
  {
    id: 'theme-light',
    label: 'Set light theme',
    detail: 'Appearance',
    action: 'theme-light',
  },
  {
    id: 'theme-dark',
    label: 'Set dark theme',
    detail: 'Appearance',
    action: 'theme-dark',
  },
  {
    id: 'theme-system',
    label: 'Use system theme',
    detail: 'Appearance',
    action: 'theme-system',
  },
];

function CommandPalette({
  capabilities,
  open,
  close,
  applyTheme,
}: {
  capabilities: Record<string,string>;
  open: boolean;
  close: () => void;
  applyTheme: (mode: ThemeMode) => void;
}) {
  const router = useRouter();
  const [query, setQuery] = useState('');
  const [selected, setSelected] = useState(0);
  const inputRef = useRef<HTMLInputElement>(null);
  const closeRef = useRef<HTMLButtonElement>(null);
  const filtered = useMemo(
    () =>
      commands.map(command=>command.href && capabilities[command.href]
        ? {...command,detail:command.detail.replace('Available',capabilities[command.href])}
        : command).filter((command) =>
        (command.label + ' ' + command.detail)
          .toLowerCase()
          .includes(query.trim().toLowerCase()),
      ),
    [query,capabilities],
  );

  useEffect(() => {
    if (!open) {
      setQuery('');
      setSelected(0);
      return;
    }
    inputRef.current?.focus();
    const timer = window.setTimeout(() => inputRef.current?.focus(), 0);
    return () => window.clearTimeout(timer);
  }, [open]);

  useEffect(() => {
    setSelected(0);
  }, [query]);

  const execute = useCallback(
    (command: Command) => {
      close();
      if (command.href) router.push(command.href);
      if (command.action === 'theme-light') applyTheme('light');
      if (command.action === 'theme-dark') applyTheme('dark');
      if (command.action === 'theme-system') applyTheme('system');
    },
    [applyTheme, close, router],
  );

  if (!open) return null;
  return (
    <div
      className="palette-overlay"
      onMouseDown={(event) => {
        if (event.target === event.currentTarget) close();
      }}
    >
      <section
        className="command-dialog"
        role="dialog"
        aria-modal="true"
        aria-label="Search commands"
        onKeyDown={(event) => {
          if (event.key === 'ArrowDown') {
            event.preventDefault();
            setSelected((current) =>
              filtered.length ? (current + 1) % filtered.length : 0,
            );
          }
          if (event.key === 'ArrowUp') {
            event.preventDefault();
            setSelected((current) =>
              filtered.length
                ? (current - 1 + filtered.length) % filtered.length
                : 0,
            );
          }
          if (event.key === 'Home' && filtered.length) {
            event.preventDefault();
            setSelected(0);
          }
          if (event.key === 'End' && filtered.length) {
            event.preventDefault();
            setSelected(filtered.length - 1);
          }
          if (event.key === 'Enter' && filtered[selected]) {
            event.preventDefault();
            execute(filtered[selected]);
          }
          if (event.key === 'Tab') {
            const focusable = Array.from(
              event.currentTarget.querySelectorAll<HTMLElement>(
                'input:not([disabled]),button:not([disabled]),[href],select:not([disabled]),textarea:not([disabled]),[tabindex]:not([tabindex="-1"])',
              ),
            ).filter(
              (element) =>
                element.getAttribute('aria-hidden') !== 'true' &&
                element.tabIndex >= 0,
            );
            if (!focusable.length) {
              event.preventDefault();
              return;
            }
            const first = focusable[0],
              last = focusable[focusable.length - 1],
              active = document.activeElement as HTMLElement;
            if (
              event.shiftKey &&
              (active === first || !event.currentTarget.contains(active))
            ) {
              event.preventDefault();
              last.focus();
            } else if (
              !event.shiftKey &&
              (active === last || !event.currentTarget.contains(active))
            ) {
              event.preventDefault();
              first.focus();
            }
          }
        }}
      >
        <div className="command-search-row">
          <ShellIcon name="search" size={18} />
          <input
            ref={inputRef}
            id="command-search-input"
            role="combobox"
            aria-label="Search commands"
            aria-expanded="true"
            aria-controls="command-results"
            aria-activedescendant={
              filtered[selected] ? 'command-result-' + selected : undefined
            }
            aria-describedby="command-results-status"
            placeholder="Search pages and actions…"
            value={query}
            onChange={(event) => setQuery(event.target.value)}
          />
          <kbd>ESC</kbd>
          <button
            ref={closeRef}
            className="icon-button command-close"
            aria-label="Close command palette"
            onClick={close}
          >
            <ShellIcon name="close" />
          </button>
        </div>
        <div
          id="command-results-status"
          className="sr-only"
          role="status"
          aria-live="polite"
          aria-atomic="true"
        >
          {filtered.length
            ? `${filtered.length} ${filtered.length === 1 ? 'command' : 'commands'} available${filtered[selected] ? `. Selected ${filtered[selected].label}` : ''}.`
            : 'No matching commands.'}
        </div>
        <div
          id="command-results"
          className="command-results"
          role="listbox"
          aria-label="Commands"
        >
          {filtered.map((command, index) => (
            <button
              id={'command-result-' + index}
              key={command.id}
              role="option"
              aria-selected={index === selected}
              tabIndex={-1}
              className={
                'command-option' + (index === selected ? ' selected' : '')
              }
              onMouseEnter={() => setSelected(index)}
              onClick={() => execute(command)}
            >
              <span>
                <strong>{command.label}</strong>
                <small>{command.detail}</small>
              </span>
              <ShellIcon name="arrow" size={15} />
            </button>
          ))}
          {!filtered.length && (
            <div className="command-empty">
              <ShellIcon name="search" size={22} />
              <strong>No matching commands</strong>
              <span>Try a different search term.</span>
            </div>
          )}
        </div>
        <footer className="command-footer">
          <span>
            <kbd>↑</kbd>
            <kbd>↓</kbd> Navigate
          </span>
          <span>
            <kbd>↵</kbd> Open
          </span>
          <span>
            <kbd>Esc</kbd> Close
          </span>
        </footer>
      </section>
    </div>
  );
}

function Notifications({ open, close }: { open: boolean; close: () => void }) {
  const closeButtonRef = useRef<HTMLButtonElement>(null);
  useEffect(() => {
    if (open) closeButtonRef.current?.focus();
  }, [open]);
  if (!open) return null;
  return (
    <div
      className="popover-panel notification-panel"
      role="dialog"
      aria-labelledby="notifications-heading"
    >
      <div className="popover-heading">
        <h2 id="notifications-heading">Notifications</h2>
        <button
          ref={closeButtonRef}
          className="icon-button"
          aria-label="Close notifications"
          onClick={close}
        >
          <ShellIcon name="close" />
        </button>
      </div>
      <div className="notification-empty" role="status">
        <span className="notification-icon">
          <ShellIcon name="bell" size={22} />
        </span>
        <strong>Notifications aren&apos;t available yet</strong>
        <p>
          Notification delivery is not connected. No activity is being tracked
          or hidden here.
        </p>
      </div>
    </div>
  );
}

export function AppShell({
  capabilities = {},
  children,
  userEmail,
}: {
  children: ReactNode;
  capabilities?: Record<string,string>;
  userEmail: string;
}) {
  const pathname = usePathname() || '/app';
  const [collapsed, setCollapsed] = useState(false);
  const [mobileOpen, setMobileOpen] = useState(false);
  const [paletteOpen, setPaletteOpen] = useState(false);
  const [notificationsOpen, setNotificationsOpen] = useState(false);
  const [accountOpen, setAccountOpen] = useState(false);
  const [themeMode, setThemeMode] = useState<ThemeMode>('system');
  const [hydrated, setHydrated] = useState(false);
  const paletteTrigger = useRef<HTMLElement | null>(null);
  const mobileTrigger = useRef<HTMLButtonElement | null>(null);
  const accountTrigger = useRef<HTMLButtonElement | null>(null);
  const notificationsTrigger = useRef<HTMLButtonElement | null>(null);
  const mobileDrawer = useRef<HTMLDivElement | null>(null);
  const mainContent = useRef<HTMLElement | null>(null);
  const notificationsWrap = useRef<HTMLDivElement | null>(null);
  const accountWrap = useRef<HTMLDivElement | null>(null);
  const mobileWasOpen = useRef(false);
  const previousPathname = useRef(pathname);
  const title = getRouteTitle(pathname);

  const closeNotifications = useCallback(() => {
    setNotificationsOpen(false);
    notificationsTrigger.current?.focus();
  }, []);

  const applyTheme = useCallback((mode: ThemeMode) => {
    setThemeMode(mode);
    if (typeof window !== 'undefined')
      localStorage.setItem('ai-platform-theme', mode);
    const dark =
      mode === 'dark' ||
      (mode === 'system' &&
        window.matchMedia('(prefers-color-scheme: dark)').matches);
    document.documentElement.dataset.theme = dark ? 'dark' : 'light';
    document.documentElement.dataset.themeMode = mode;
    document.documentElement.classList.toggle('dark', dark);
    document.documentElement.classList.toggle('light', !dark);
  }, []);

  useEffect(() => {
    try {
      setCollapsed(localStorage.getItem(sidebarPreferenceKey) === 'true');
    } catch {
      // A restricted browser can still use the current in-memory preference.
    }
    setHydrated(true);
  }, []);

  useEffect(() => {
    const stored = localStorage.getItem('ai-platform-theme');
    const mode: ThemeMode =
      stored === 'light' || stored === 'dark' || stored === 'system'
        ? stored
        : 'system';
    setThemeMode(mode);
    applyTheme(mode);
  }, [applyTheme]);

  useEffect(() => {
    const media = window.matchMedia('(prefers-color-scheme: dark)');
    const updateSystem = () => {
      if (themeMode === 'system') applyTheme('system');
    };
    media.addEventListener('change', updateSystem);
    return () => media.removeEventListener('change', updateSystem);
  }, [themeMode, applyTheme]);

  useEffect(() => {
    if (!mobileOpen) return;
    const previousOverflow = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    return () => {
      document.body.style.overflow = previousOverflow;
    };
  }, [mobileOpen]);

  useEffect(() => {
    if (mobileOpen) {
      mobileWasOpen.current = true;
      mobileDrawer.current
        ?.querySelector<HTMLButtonElement>(
          'button[aria-label="Close navigation"]',
        )
        ?.focus();
    } else if (mobileWasOpen.current) {
      mobileTrigger.current?.focus();
      mobileWasOpen.current = false;
    }
  }, [mobileOpen]);

  useEffect(() => {
    if (!notificationsOpen && !accountOpen) return;
    const onPointerDown = (event: PointerEvent) => {
      const target = event.target as Node | null;
      if (
        notificationsOpen &&
        target &&
        !notificationsWrap.current?.contains(target)
      )
        setNotificationsOpen(false);
      if (accountOpen && target && !accountWrap.current?.contains(target))
        setAccountOpen(false);
    };
    document.addEventListener('pointerdown', onPointerDown, true);
    return () =>
      document.removeEventListener('pointerdown', onPointerDown, true);
  }, [notificationsOpen, accountOpen]);

  useEffect(() => {
    function onKeyDown(event: KeyboardEvent) {
      const target = event.target as HTMLElement | null;
      const typing =
        target?.tagName === 'INPUT' ||
        target?.tagName === 'TEXTAREA' ||
        target?.tagName === 'SELECT' ||
        target?.isContentEditable;
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k') {
        event.preventDefault();
        if (!paletteOpen)
          paletteTrigger.current = document.activeElement as HTMLElement;
        setPaletteOpen(true);
      } else if (event.key === 'Escape') {
        if (paletteOpen) setPaletteOpen(false);
        else if (mobileOpen) setMobileOpen(false);
        else if (notificationsOpen) {
          setNotificationsOpen(false);
          notificationsTrigger.current?.focus();
        } else if (accountOpen) {
          setAccountOpen(false);
          accountTrigger.current?.focus();
        }
      } else if (
        !typing &&
        event.key === '/' &&
        !event.metaKey &&
        !event.ctrlKey
      ) {
        event.preventDefault();
        paletteTrigger.current = document.activeElement as HTMLElement;
        setPaletteOpen(true);
      }
    }
    window.addEventListener('keydown', onKeyDown, true);
    return () => window.removeEventListener('keydown', onKeyDown, true);
  }, [paletteOpen, mobileOpen, notificationsOpen, accountOpen]);

  useEffect(() => {
    if (!paletteOpen) paletteTrigger.current?.focus?.();
  }, [paletteOpen]);

  useEffect(() => {
    if (previousPathname.current !== pathname) {
      previousPathname.current = pathname;
      mobileWasOpen.current = false;
      setMobileOpen(false);
      setNotificationsOpen(false);
      setAccountOpen(false);
      window.requestAnimationFrame(() => mainContent.current?.focus());
    }
  }, [pathname]);

  const accountLabel = `Open account menu: ${initials(userEmail)} ${userEmail}`;
  const navigation = (
    <nav className="sidebar-navigation" aria-label="Application navigation">
      {navigationGroups.map((group) => (
        <section className="navigation-group" key={group.label}>
          <h2 className="navigation-group-label">{group.label}</h2>
          {group.items.map((item) => (
            <Link
              key={item.href}
              href={item.href}
              aria-label={
                [item.label, capabilities[item.href]].filter(Boolean).join(' · ')
              }
              title={
                [item.label, item.description, capabilities[item.href]].filter(Boolean).join(' · ')
              }
              aria-current={
                isNavigationActive(pathname, item) ? 'page' : undefined
              }
              className={
                'navigation-link' +
                (isNavigationActive(pathname, item) ? ' active' : '')
              }
              onClick={event => {
                if (item.href === '/app/chat' && pathname === item.href && !event.ctrlKey && !event.metaKey && !event.shiftKey && !event.altKey) {
                  event.preventDefault();
                  window.dispatchEvent(new Event('thinkframe:new-chat'));
                }
                setMobileOpen(false);
              }}
            >
              <ShellIcon name={item.icon} size={18} />
              <span className="navigation-link-label">{item.label}</span>
              {capabilities[item.href] && (
                <span className="navigation-status">{capabilities[item.href]}</span>
              )}
            </Link>
          ))}
        </section>
      ))}
    </nav>
  );

  return (
    <div
      className={'app-frame' + (collapsed ? ' sidebar-collapsed' : '')}
      data-app-shell-hydrated={hydrated ? 'true' : 'false'}
    >
      <a className="skip-to-content" href="#main-content">
        Skip to main content
      </a>
      <aside className="app-sidebar" aria-label="Sidebar" inert={paletteOpen}>
        <div className="sidebar-brand">
          <BrandLink workspace />
          <button
            className="icon-button sidebar-collapse"
            aria-label={collapsed ? 'Expand sidebar' : 'Collapse sidebar'}
            title={collapsed ? 'Expand sidebar' : 'Collapse sidebar'}
            onClick={() => {
              const next = !collapsed;
              setCollapsed(next);
              try {
                localStorage.setItem(sidebarPreferenceKey, String(next));
              } catch {
                // Local persistence is optional.
              }
            }}
          >
            <ShellIcon name="panel" size={17} />
          </button>
        </div>
        {navigation}
        <div className="sidebar-bottom">
          <Link
            className="sidebar-help"
            href="/app/help"
            aria-label="Help & support"
            aria-current={pathname === '/app/help' ? 'page' : undefined}
          >
            <ShellIcon name="help" />
            <span>Help & support</span>
          </Link>
          <div className="sidebar-status">
            <span className="status-dot" />
            <span>Workspace foundation</span>
          </div>
        </div>
      </aside>

      {mobileOpen && (
        <div
          className="mobile-nav-overlay"
          onMouseDown={(event) => {
            if (event.target === event.currentTarget) setMobileOpen(false);
          }}
        >
          <div
            ref={mobileDrawer}
            className="mobile-nav-drawer"
            role="dialog"
            aria-modal="true"
            aria-label="Application navigation"
            onKeyDown={(event) => {
              if (event.key !== 'Tab') return;
              const focusable = Array.from(
                mobileDrawer.current?.querySelectorAll<HTMLElement>(
                  'a[href],button:not([disabled])',
                ) ?? [],
              ).filter(
                (element) =>
                  !element.hasAttribute('disabled') &&
                  element.getAttribute('aria-hidden') !== 'true',
              );
              if (!focusable.length) {
                event.preventDefault();
                return;
              }
              const first = focusable[0],
                last = focusable[focusable.length - 1],
                active = document.activeElement as HTMLElement;
              if (
                event.shiftKey &&
                (active === first || !mobileDrawer.current?.contains(active))
              ) {
                event.preventDefault();
                last.focus();
              } else if (
                !event.shiftKey &&
                (active === last || !mobileDrawer.current?.contains(active))
              ) {
                event.preventDefault();
                first.focus();
              }
            }}
          >
            <div className="sidebar-brand">
              <BrandLink workspace />
              <button
                className="icon-button"
                aria-label="Close navigation"
                onClick={() => setMobileOpen(false)}
              >
                <ShellIcon name="close" />
              </button>
            </div>
            {navigation}
            <Link
              className="sidebar-help"
              href="/app/help"
              aria-current={pathname === '/app/help' ? 'page' : undefined}
              onClick={() => setMobileOpen(false)}
            >
              <ShellIcon name="help" />
              <span>Help & support</span>
            </Link>
          </div>
        </div>
      )}

      <div className="app-main" inert={paletteOpen}>
        <header className="app-topbar">
          <div className="topbar-left">
            <button
              ref={mobileTrigger}
              className="icon-button mobile-menu-trigger"
              aria-label="Open navigation"
              aria-expanded={mobileOpen}
              onClick={() => setMobileOpen(true)}
            >
              <ShellIcon name="menu" />
            </button>
            <Breadcrumbs pathname={pathname} />
          </div>
          <div className="topbar-actions">
            <WorkspaceSelector />
            <button
              className="command-trigger"
              aria-label="Search ⌘ K — Open command palette"
              aria-expanded={paletteOpen}
              aria-haspopup="dialog"
              onClick={(event) => {
                paletteTrigger.current = event.currentTarget;
                setPaletteOpen(true);
              }}
            >
              <ShellIcon name="command" size={16} />
              <span>Search</span>
              <kbd>⌘ K</kbd>
            </button>
            <div ref={notificationsWrap} className="topbar-popover-wrap">
              <button
                ref={notificationsTrigger}
                className="icon-button"
                aria-label="Notifications"
                aria-expanded={notificationsOpen}
                onClick={() => {
                  setNotificationsOpen((v) => !v);
                  setAccountOpen(false);
                }}
              >
                <ShellIcon name="bell" />
              </button>
              <Notifications
                open={notificationsOpen}
                close={closeNotifications}
              />
            </div>
            <label className="theme-select-label">
              <ShellIcon
                name={
                  themeMode === 'dark'
                    ? 'moon'
                    : themeMode === 'light'
                      ? 'sun'
                      : 'monitor'
                }
                size={16}
              />
              <select
                aria-label="Theme"
                value={themeMode}
                onChange={(event) =>
                  applyTheme(event.target.value as ThemeMode)
                }
              >
                <option value="system">System</option>
                <option value="light">Light</option>
                <option value="dark">Dark</option>
              </select>
            </label>
            <div ref={accountWrap} className="topbar-popover-wrap">
              <button
                ref={accountTrigger}
                className="account-trigger"
                aria-label={accountLabel}
                aria-expanded={accountOpen}
                onClick={() => {
                  setAccountOpen((v) => !v);
                  setNotificationsOpen(false);
                }}
              >
                <span className="account-avatar">{initials(userEmail)}</span>
                <span className="account-email">{' ' + userEmail}</span>
                <ShellIcon name="chevron-down" size={14} />
              </button>
              {accountOpen && (
                <UserMenu
                  email={userEmail}
                  close={() => setAccountOpen(false)}
                />
              )}
            </div>
          </div>
        </header>
        <main
          ref={mainContent}
          id="main-content"
          className="app-content"
          tabIndex={-1}
        >
          <div className="page-title-row">
            <div>
              <p className="page-eyebrow">{brand.name} workspace</p>
              <h1>{title}</h1>
            </div>
            {pathname === '/app' && (
              <span className="page-status-pill">
                <span className="status-dot" />
                Foundation
              </span>
            )}
          </div>
          <AccountContext.Provider
            value={{ userEmail, themeMode, applyTheme, hydrated }}
          >
            {children}
          </AccountContext.Provider>
        </main>
      </div>
      <CommandPalette
        capabilities={capabilities}
        open={paletteOpen}
        close={() => setPaletteOpen(false)}
        applyTheme={applyTheme}
      />
    </div>
  );
}
