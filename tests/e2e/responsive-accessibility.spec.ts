import { expect, test, type Page } from '@playwright/test';
import axeCore from 'axe-core';

const email = process.env.E2E_TEST_EMAIL;
const password = process.env.E2E_TEST_PASSWORD;
const viewports = [
  { width: 375, height: 812 },
  { width: 430, height: 932 },
  { width: 768, height: 1024 },
  { width: 1024, height: 768 },
  { width: 1440, height: 900 },
  { width: 1920, height: 1080 },
];

async function login(page: Page) {
  if (!email || !password) throw new Error('Missing disposable E2E fixture credentials.');
  await page.goto('/login');
  await expect(page.locator('[data-auth-hydrated="true"]')).toBeVisible();
  await page.getByLabel('Email').fill(email);
  await page.getByLabel('Password').fill(password);
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page).toHaveURL(/\/app(?:$|\/)/);
  await expect(page.locator('[data-app-shell-hydrated="true"]')).toBeVisible();
  await expect(page.getByLabel('Active workspace')).toBeEnabled();
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  if (process.env.PYTHON_DASHBOARD_READS_ENABLED === 'true') {
    await expect(page.getByRole('region', { name: 'Workspace summary' })).toBeVisible();
  }
}

async function assertNoOverflow(page: Page) {
  const dimensions = await page.evaluate(() => ({
    viewport: window.innerWidth,
    html: document.documentElement.scrollWidth,
    body: document.body.scrollWidth,
  }));
  expect(dimensions.html, JSON.stringify(dimensions)).toBeLessThanOrEqual(dimensions.viewport);
  expect(dimensions.body, JSON.stringify(dimensions)).toBeLessThanOrEqual(dimensions.viewport);
}

test.describe('authenticated responsive shell', () => {
  for (const viewport of viewports) {
    test(`${viewport.width}x${viewport.height}`, async ({ page }) => {
      test.setTimeout(90000);
      await page.setViewportSize(viewport);
      await login(page);
      const mainContent = page.locator('#main-content');
      await expect(mainContent).toBeVisible();
      const rootFontSize = await page.locator('html').evaluate((element) =>
        Number.parseFloat(getComputedStyle(element).fontSize),
      );
      await expect(mainContent).toHaveCSS('max-width', `${90 * rootFontSize}px`);
      await expect(page.getByLabel('Active workspace')).toBeVisible();
      await expect(page.getByLabel('Theme')).toBeVisible();
      await assertNoOverflow(page);
      await page.screenshot({ path: `test-results/shell-${viewport.width}x${viewport.height}.png` });

      await page.goto('/app/profile');
      await expect(page.getByRole('heading', { name: 'Profile details' })).toBeVisible();
      await assertNoOverflow(page);

      for (const [path, heading] of [
        ['/app/account-settings', 'Manage your account'],
        ['/app/team', 'Workspace team'],
        ['/app/settings', 'Workspace settings'],
        ['/app/help', 'Get help with your workspace'],
      ]) {
        await page.goto(path);
        await expect(
          page.getByRole('heading', { name: heading, level: 2, exact: true }),
        ).toBeVisible();
        await expect(page.locator('[data-app-shell-hydrated="true"]')).toBeVisible();
        if (path === '/app/team') {
          await expect(page.getByRole('button', { name: 'Create invitation' })).toBeEnabled();
        }
        if (path === '/app/settings') {
          await expect(page.getByRole('button', { name: 'Save settings' })).toBeEnabled();
        }
        await assertNoOverflow(page);
      }

      await page.getByRole('button', { name: /Open command palette/ }).click();
      const palette = page.getByRole('dialog', { name: 'Search commands' });
      await expect(palette).toBeVisible();
      const paletteBox = await palette.boundingBox();
      expect(paletteBox).not.toBeNull();
      expect(paletteBox!.x).toBeGreaterThanOrEqual(0);
      expect(paletteBox!.y).toBeGreaterThanOrEqual(0);
      expect(paletteBox!.x + paletteBox!.width).toBeLessThanOrEqual(viewport.width);
      expect(paletteBox!.y + paletteBox!.height).toBeLessThanOrEqual(viewport.height);
      await page.screenshot({ path: `test-results/palette-${viewport.width}x${viewport.height}.png` });
      await page.keyboard.press('Escape');

      await page.getByRole('button', { name: 'Notifications' }).click();
      const notifications = page.getByRole('dialog', { name: 'Notifications' });
      const notificationBox = await notifications.boundingBox();
      expect(notificationBox).not.toBeNull();
      expect(notificationBox!.x).toBeGreaterThanOrEqual(0);
      expect(notificationBox!.x + notificationBox!.width).toBeLessThanOrEqual(viewport.width);
      await page.screenshot({ path: `test-results/notifications-${viewport.width}x${viewport.height}.png` });
      await page.keyboard.press('Escape');

      if (viewport.width <= 430) {
        await page.getByRole('button', { name: 'Open navigation' }).click();
        const drawer = page.getByRole('dialog', { name: 'Application navigation' });
        const drawerBox = await drawer.boundingBox();
        expect(drawerBox).not.toBeNull();
        expect(drawerBox!.width).toBeLessThanOrEqual(viewport.width);
        expect(drawerBox!.height).toBeGreaterThanOrEqual(viewport.height - 1);
        await page.screenshot({ path: `test-results/drawer-${viewport.width}x${viewport.height}.png` });
        await page.keyboard.press('Escape');
      }
    });
  }
});

test('axe-core checks dashboard/profile, themes, command palette, notifications and drawer', async ({ page }) => {
  test.setTimeout(120000);
  if (!email || !password) throw new Error('Missing disposable E2E fixture credentials.');
  await page.goto('/login');
  await expect(page.locator('[data-auth-hydrated="true"]')).toBeVisible();
  await page.getByLabel('Email').fill(email);
  await page.getByLabel('Password').fill(password);
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page).toHaveURL(/\/app(?:$|\/)/);
  await expect(page.locator('[data-app-shell-hydrated="true"]')).toBeVisible();
  await expect(page.getByLabel('Active workspace')).toBeEnabled();
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  await expect(page.getByLabel('Theme')).toBeEnabled();

  async function scan(state: string) {
    await page.addScriptTag({ content: axeCore.source });
    const result = await page.evaluate(async () => {
      const axe = (window as any).axe;
      if (!axe) throw new Error('Bundled axe-core did not load.');
      return axe.run(document, {
        runOnly: { type: 'tag', values: ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'best-practice'] },
      });
    });
    const summary = result.violations.map((violation: any) => ({
      id: violation.id,
      impact: violation.impact,
      description: violation.description,
      targets: violation.nodes.map((node: any) => node.target),
    }));
    await test.info().attach(`axe-${state}.json`, {
      body: JSON.stringify(summary, null, 2),
      contentType: 'application/json',
    });
    expect(result.violations, `axe violations in ${state}: ${JSON.stringify(summary, null, 2)}`).toEqual([]);
  }

  if (process.env.PYTHON_DASHBOARD_READS_ENABLED === 'true') {
    await expect(page.getByRole('region', { name: 'Workspace summary' })).toBeVisible();
  }
  await scan('dashboard-system');
  await page.getByLabel('Theme').selectOption('dark');
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
  await scan('dashboard-dark');

  // Navigation can return before the streamed authenticated layout and
  // client-loaded profile are ready. Assert the intended screen, not a
  // transient document, before auditing it.
  await page.goto('/app/profile');
  await expect(page).toHaveURL(/\/app\/profile$/);
  await expect(page.locator('[data-app-shell-hydrated="true"]')).toBeVisible();
  await expect(
    page.getByRole('heading', { name: 'Profile', level: 1, exact: true }),
  ).toBeVisible();
  await expect(
    page.getByRole('heading', { name: 'Profile details' }),
  ).toBeVisible();
  await expect(page.getByRole('button', { name: 'Save profile' })).toBeEnabled();
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
  await scan('profile-dark');

  await page.getByLabel('Theme').selectOption('light');
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'light');
  await scan('profile-light');

  for (const [path, heading, control] of [
    ['/app/account-settings', 'Manage your account', 'Appearance theme'],
    ['/app/team', 'Workspace team', 'Email'],
    ['/app/settings', 'Workspace settings', 'Workspace name'],
    ['/app/help', 'Get help with your workspace', ''],
  ]) {
    await page.goto(path);
    await expect(
      page.getByRole('heading', { name: heading, level: 2, exact: true }),
    ).toBeVisible();
    await expect(page.locator('[data-app-shell-hydrated="true"]')).toBeVisible();
    if (control) await expect(page.getByLabel(control, { exact: true })).toBeEnabled();
    for (const theme of ['light', 'dark']) {
      await page.getByLabel('Theme', { exact: true }).selectOption(theme);
      await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
      await scan(path.slice('/app/'.length) + '-' + theme);
    }
  }

  await page.getByRole('button', { name: /Open command palette/ }).click();
  const palette = page.getByRole('dialog', { name: 'Search commands' });
  await expect(palette).toBeVisible();
  await scan('command-palette');
  await page.keyboard.press('Escape');
  await expect(palette).toBeHidden();

  await page.getByRole('button', { name: 'Notifications' }).click();
  const notifications = page.getByRole('dialog', { name: 'Notifications' });
  await expect(notifications).toBeVisible();
  await scan('notifications');
  await page.keyboard.press('Escape');
  await expect(notifications).toBeHidden();

  await page.setViewportSize({ width: 375, height: 812 });
  await page.getByRole('button', { name: 'Open navigation' }).click();
  await expect(
    page.getByRole('dialog', { name: 'Application navigation' }),
  ).toBeVisible();
  await scan('mobile-drawer');
});
