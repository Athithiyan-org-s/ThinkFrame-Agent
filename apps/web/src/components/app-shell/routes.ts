import type { ShellIconName } from './icons';

export type NavigationItem = {
  label: string;
  href: string;
  icon: ShellIconName;
  description?: string;
  availability: 'available' | 'planned' | 'conditional';
  phaseOwner?: string;
};
export type NavigationGroup = { label: string; items: NavigationItem[] };

export const navigationGroups: NavigationGroup[] = [
  {
    label: 'Main',
    items: [
      {
        label: 'Dashboard',
        href: '/app',
        icon: 'home',
        availability: 'available',
      },
    ],
  },
  {
    label: 'AI workspace',
    items: [
      {
        label: 'Projects', href: '/app/projects', icon: 'building', availability: 'available',
      },
      {
        label: 'Library', href: '/app/library', icon: 'book', availability: 'available',
      },
      {
        label: 'Objectives', href: '/app/objectives', icon: 'workflow', availability: 'available',
      },
      {
        label: 'Chat',
        phaseOwner: 'Phase 06',
        href: '/app/chat',
        icon: 'message',
        description: 'AI conversations',
        availability: 'available',
      },
      {
        label: 'Models',
        phaseOwner: 'Phase 07',
        href: '/app/models',
        icon: 'layers',
        description: 'Read-only model catalog preview',
        availability: 'available',
      },
      {
        label: 'Compare',
        phaseOwner: 'Phase 06',
        href: '/app/compare',
        icon: 'scale',
        description: 'Compare models',
        availability: 'available',
      },
      {
        label: 'Agents',
        phaseOwner: 'Phase 06',
        href: '/app/agents',
        icon: 'bot',
        description: 'Agent builder',
        availability: 'available',
      },
      {
        label: 'Agent teams',
        phaseOwner: 'Phase 07',
        href: '/app/agent-teams',
        icon: 'users',
        description: 'Multi-agent teams',
        availability: 'available',
      },
      {
        label: 'Workflows',
        phaseOwner: 'Phase 10',
        href: '/app/workflows',
        icon: 'workflow',
        description: 'Workflow automation',
        availability: 'available',
      },
    ],
  },
  {
    label: 'Knowledge & productivity',
    items: [
      {
        label: 'Knowledge',
        phaseOwner: 'Phase 08',
        href: '/app/knowledge',
        icon: 'book',
        availability: 'available',
      },
      {
        label: 'Documents',
        phaseOwner: 'Phase 08',
        href: '/app/documents',
        icon: 'file',
        availability: 'available',
      },
      {
        label: 'Research',
        phaseOwner: 'Phase 08',
        href: '/app/research',
        icon: 'search',
        availability: 'available',
      },
      {
        label: 'Data analysis',
        phaseOwner: 'Phase 09',
        href: '/app/data',
        icon: 'scale',
        availability: 'available',
        description: 'Bounded local CSV analysis',
      },
      {
        label: 'Coding',
        phaseOwner: 'Phase 15',
        href: '/app/coding',
        icon: 'code',
        availability: 'available',
      },
      {
        label: 'Creative',
        phaseOwner: 'Phase 15',
        href: '/app/creative',
        icon: 'file',
        description: 'Local text concepts, scripts and storyboards',
        availability: 'available',
      },
      {
        label: 'Media',
        phaseOwner: 'Phase 16',
        href: '/app/media',
        icon: 'file',
        description: 'Inspect bounded image, audio and video container samples',
        availability: 'available',
      },
    ],
  },
  {
    label: 'Operations',
    items: [
      {
        label: 'Managed training',
        phaseOwner: 'Phase 17',
        href: '/app/training',
        icon: 'layers',
        description: 'Registered profile reviews, durable training jobs and private checkpoint lifecycle',
        availability: 'available',
      },
      {
        label: 'Templates and marketplace',
        phaseOwner: 'Phase 18',
        href: '/app/marketplace',
        icon: 'layers',
        availability: 'available',
        description: 'Private versions, reviewed installations, publication and scoped sharing',
      },
      {
        label: 'Approvals',
        phaseOwner: 'Phase 10',
        href: '/app/approvals',
        icon: 'check',
        availability: 'conditional',
      },
      {
        label: 'Integrations',
        phaseOwner: 'Phase 09',
        href: '/app/integrations',
        icon: 'plug',
        availability: 'available',
      },
      {
        label: 'Activity',
        phaseOwner: 'Phase 12',
        href: '/app/activity',
        icon: 'activity',
        availability: 'available',
      },
    ],
  },
  {
    label: 'Workspace',
    items: [
      {
        label: 'Workspaces',
        href: '/app/workspaces',
        icon: 'building',
        availability: 'available',
      },
      {
        label: 'Team',
        phaseOwner: 'Phase 04',
        href: '/app/team',
        icon: 'users',
        availability: 'available',
        description: 'Workspace team management (select a workspace first)',
      },
      {
        label: 'Workspace settings',
        phaseOwner: 'Phase 04',
        href: '/app/settings',
        icon: 'settings',
        availability: 'available',
        description: 'Workspace settings (select a workspace first)',
      },
    ],
  },
  {
    label: 'Account',
    items: [
      {
        label: 'Profile',
        href: '/app/profile',
        icon: 'user',
        availability: 'available',
      },
      {
        label: 'Account settings',
        phaseOwner: 'Phase 04',
        href: '/app/account-settings',
        icon: 'settings',
        description: 'Account, appearance and security settings',
        availability: 'available',
      },
    ],
  },
];

export const navigationItems = navigationGroups.flatMap((group) => group.items);

export const routeLabels: Record<string, string> = Object.fromEntries(
  navigationItems.map((item) => [item.href, item.label]),
);

routeLabels['/app/help'] = 'Help & support';
routeLabels['/app/workspaces/[workspaceId]/team'] = 'Team';
routeLabels['/app/workspaces/[workspaceId]/settings'] = 'Workspace settings';

export function isNavigationActive(
  pathname: string,
  item: NavigationItem,
): boolean {
  if (item.href === '/app') return pathname === '/app' || pathname === '/app/';
  if (item.href === '/app/workspaces') return pathname === item.href;
  if (item.href === '/app/team')
    return pathname === item.href || pathname.endsWith('/team');
  if (item.href === '/app/settings')
    return pathname === item.href || pathname.endsWith('/settings');
  return pathname === item.href || pathname.startsWith(item.href + '/');
}

export function getRouteTitle(pathname: string): string {
  if (pathname === '/app' || pathname === '/app/') return 'Dashboard';
  if (pathname.startsWith('/app/workspaces/')) {
    const parts = pathname.split('/').filter(Boolean);
    return parts[parts.length - 1] === 'team'
      ? 'Team'
      : parts[parts.length - 1] === 'settings'
        ? 'Workspace settings'
        : 'Workspace';
  }
  return (
    routeLabels[pathname] ||
    navigationItems.find((item) => pathname.startsWith(item.href + '/'))
      ?.label ||
    'Workspace'
  );
}

export function getBreadcrumbs(
  pathname: string,
): { label: string; href: string; current: boolean }[] {
  const parts = pathname.split('/').filter(Boolean);
  if (parts[0] !== 'app') return [];
  const crumbs: { label: string; href: string; current: boolean }[] = [
    { label: 'Dashboard', href: '/app', current: parts.length === 1 },
  ];
  let href = '/app';
  for (let i = 1; i < parts.length; i++) {
    const segment = parts[i];
    if (segment === 'app') continue;
    if (segment === 'workspaces') {
      href = '/app/workspaces';
      crumbs.push({
        label: 'Workspaces',
        href,
        current: i === parts.length - 1,
      });
    } else if (
      i > 0 &&
      parts[i - 1] === 'workspaces' &&
      segment !== 'team' &&
      segment !== 'settings'
    ) {
      crumbs.push({
        label: 'Workspace',
        href: '/app/workspaces',
        current: false,
      });
      href = '/app/workspaces';
    } else {
      href = '/app/' + parts.slice(1, i + 1).join('/');
      const label = getRouteTitle(href);
      crumbs.push({
        label,
        href:
          label === 'Workspace settings' || label === 'Team'
            ? '/app/workspaces'
            : href,
        current: i === parts.length - 1,
      });
    }
  }
  return crumbs.filter(
    (crumb, index) => index === 0 || crumb.label !== crumbs[index - 1].label,
  );
}
