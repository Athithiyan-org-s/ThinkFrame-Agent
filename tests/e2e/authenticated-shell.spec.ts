import { expect, test, type Page } from '@playwright/test';

const email = process.env.E2E_TEST_EMAIL;
const password = process.env.E2E_TEST_PASSWORD;

async function login(page: Page) {
  if (!email || !password)
    throw new Error('Disposable E2E credentials are missing.');
  await page.goto('/login');
  await expect(page.locator('[data-auth-hydrated="true"]')).toBeVisible();
  await page.getByLabel('Email').fill(email);
  await page.getByLabel('Password').fill(password);
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page).toHaveURL(/\/app(?:$|\/)/);
  await expect(page.locator('[data-app-shell-hydrated="true"]')).toBeVisible();
  await expect(page.getByLabel('Active workspace')).toBeEnabled();
  await expect(
    page.getByRole('heading', { name: 'Dashboard', level: 1 }),
  ).toBeVisible();
}

test.describe('authenticated Phase 05 shell', () => {
  test('real login protects dashboard and renders shell', async ({ page }) => {
    await login(page);
    const navigation = page
      .getByRole('navigation', { name: 'Application navigation' })
      .first();
    await expect(navigation).toBeVisible();
    await expect(
      navigation.getByRole('link', { name: 'Dashboard', exact: true }),
    ).toHaveAttribute('aria-current', 'page');
    await expect(page.getByLabel('Active workspace')).toBeEnabled();
  });

  test('models preview renders a read-only catalog and fits mobile', async ({
    page,
  }) => {
    test.skip(
      process.env.PYTHON_MODEL_HUB_ENABLED === 'true',
      'Legacy preview rollback only',
    );
    const discoveredAt = '2026-12-06T00:00:00.000Z';
    await login(page);
    await page.route(
      (url) => url.pathname === '/api/ai/models',
      async (route) => {
        await route.fulfill({
          json: {
            data: {
              discoveredAt,
              totalDiscovered: 1,
              zeroPriceCandidates: 1,
              verifiedHostedFree: 0,
              inferenceEnabled: false,
              catalogSource: 'live-discovery',
              models: [
                {
                  providerId: 'openrouter',
                  providerModelId: 'example/browser-fixture:free',
                  displayName: 'Synthetic browser model',
                  inputModalities: ['text'],
                  outputModalities: ['text'],
                  contextWindow: 8192,
                  accessClass: 'unknown',
                  catalogZeroPriceCandidate: true,
                  discoveredAt,
                  evidenceUrl: 'https://openrouter.ai/api/v1/models',
                  verificationStatus: 'unknown',
                  freeEligible: false,
                  commercialUse: 'unknown',
                  paymentMethodRequired: 'unknown',
                },
              ],
              nextOffset: null,
            },
          },
        });
      },
    );
    await page
      .getByRole('navigation', { name: 'Application navigation' })
      .first()
      .getByRole('link', { name: 'Models', exact: true })
      .click();
    await expect(page).toHaveURL(/\/app\/models$/);
    await expect(
      page.getByRole('heading', { name: 'Synthetic browser model' }),
    ).toBeVisible();
    await expect(page.getByRole('note')).toContainText(
      'AI execution is disabled',
    );
    await expect(
      page.getByText('Zero-price candidate — not verified'),
    ).toBeVisible();
    await expect(page.getByRole('button', { name: 'Next' })).toBeDisabled();

    await page.setViewportSize({ width: 375, height: 812 });
    await expect
      .poll(() => page.evaluate(() => document.documentElement.scrollWidth))
      .toBeLessThanOrEqual(375);
  });

  test('authenticated Model Hub through private Python registry', async ({
    page,
  }) => {
    test.skip(
      process.env.PYTHON_MODEL_HUB_ENABLED !== 'true',
      'Private Hub acceptance only',
    );
    await login(page);
    await page
      .getByRole('navigation', { name: 'Application navigation' })
      .first()
      .getByRole('link', { name: 'Models', exact: true })
      .click();
    await expect(
      page.getByRole('heading', { name: 'Model Hub' }),
    ).toBeVisible();
    await expect(
      page.getByRole('heading', { name: 'Synthetic Hub Alpha' }),
    ).toBeVisible();
    await expect(
      page.getByText('Zero-price candidate — not verified'),
    ).toBeVisible();
    await page
      .getByRole('button', { name: 'View details for Synthetic Hub Alpha' })
      .click();
    const details = page.getByRole('region', { name: 'Model details' });
    await expect(details.getByText('fixture/hub-alpha:free')).toBeVisible();
    await expect(details.getByText('Execution is disabled.')).toBeVisible();
    if (process.env.PYTHON_MODEL_HUB_PREFERENCES_ENABLED === 'true') {
      await expect(
        page.getByRole('button', {
          name: 'Open recent openrouter / fixture/hub-alpha:free',
        }),
      ).toBeVisible();
      await page
        .getByRole('button', { name: 'Save current model as favorite' })
        .click();
      await expect(
        page.getByRole('button', {
          name: 'Open favorite openrouter / fixture/hub-alpha:free',
        }),
      ).toBeVisible();
      await page.reload();
      await page
        .getByRole('button', {
          name: 'Open favorite openrouter / fixture/hub-alpha:free',
        })
        .click();
      await expect(details.getByText('fixture/hub-alpha:free')).toBeVisible();
      await page
        .getByRole('button', { name: 'Remove current favorite' })
        .click();
      await expect(
        page.getByRole('button', {
          name: 'Open favorite openrouter / fixture/hub-alpha:free',
        }),
      ).toHaveCount(0);
    }
    await page.getByRole('button', { name: 'Close details' }).click();
    await page.getByLabel('Catalog filter').selectOption('all');
    await page.getByLabel('Search models').fill('beta');
    await page.getByLabel('Input capability').selectOption('text');
    await page.getByLabel('Output capability').selectOption('text');
    await page.getByRole('button', { name: 'Search catalog' }).click();
    await expect(
      page.getByRole('heading', { name: 'Synthetic Hub Beta' }),
    ).toBeVisible();
    await expect(page.getByText('Paid catalog entry — blocked')).toBeVisible();
    await page.getByLabel('Search models').fill('no-such-model');
    await page.getByRole('button', { name: 'Search catalog' }).click();
    await expect(page.getByText('No matching models.')).toBeVisible();
    await page.getByLabel('Provider', { exact: true }).selectOption('groq');
    await page.getByLabel('Search models').fill('');
    await page.getByLabel('Input capability').selectOption('');
    await page.getByLabel('Output capability').selectOption('');
    await page.getByRole('button', { name: 'Search catalog' }).click();
    await expect(
      page.getByRole('heading', { name: 'Synthetic Hub Direct' }),
    ).toBeVisible();
    await expect(page.getByText('Eligibility unknown — blocked')).toBeVisible();
    await page
      .getByRole('button', { name: 'View details for Synthetic Hub Direct' })
      .click();
    await expect(
      page
        .getByRole('region', { name: 'Model details' })
        .getByText('fixture/hub-direct'),
    ).toBeVisible();
    await expect(page.getByRole('button', { name: 'Run model' })).toHaveCount(
      0,
    );
  });

  test('profile and workspace settings navigation', async ({ page }) => {
    await login(page);
    const navigation = page
      .getByRole('navigation', { name: 'Application navigation' })
      .first();
    await navigation
      .getByRole('link', { name: 'Profile', exact: true })
      .click();
    await expect(page).toHaveURL(/\/app\/profile$/);
    await expect(
      page.getByRole('heading', { name: 'Profile details' }),
    ).toBeVisible();
    await expect(
      page.getByRole('navigation', { name: 'Breadcrumb' }),
    ).toContainText('Profile');
    await page.goto('/app/settings');
    await expect(page).toHaveURL(/\/app\/workspaces\/[^/]+\/settings$/);
    await expect(
      page
        .locator('.app-content')
        .getByRole('heading', { name: 'Workspace settings', level: 1 }),
    ).toBeVisible();
  });

  test('authorized workspace creation and switching', async ({ page }) => {
    await login(page);
    const workspaceName = `Phase05 E2E Workspace ${Date.now()}`;
    const creation = await page.evaluate(
      async (payload) => {
        const response = await fetch('/api/workspaces', {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify(payload),
        });
        return { status: response.status, body: await response.json() };
      },
      {
        name: 'Phase05 E2E Org',
        slug: `phase05-${Date.now()}`,
        workspaceName,
      },
    );
    expect(creation.status).toBe(201);
    const workspaceId = creation.body.workspaceId;
    await page.goto('/app/workspaces');
    await expect(
      page.locator('.workspace-row').filter({ hasText: workspaceName }),
    ).toBeVisible();
    await page.goto('/app');
    const switchResponse = page.waitForResponse(
      (response) =>
        response.url().includes('/api/workspaces/active') &&
        response.request().method() === 'POST',
    );
    await page.getByLabel('Active workspace').selectOption(workspaceId);
    expect((await switchResponse).status()).toBe(200);
    await expect
      .poll(() =>
        page.evaluate(async () => {
          const response = await fetch('/api/workspaces/active', {
            cache: 'no-store',
            credentials: 'same-origin',
          });
          if (!response.ok) throw new Error('Workspace lookup failed.');
          return (await response.json()).activeWorkspaceId;
        }),
      )
      .toBe(workspaceId);
    await expect(page.getByLabel('Active workspace')).toHaveValue(workspaceId);
    // Use browser cookies, not the separate HTTP client's secure-cookie rules.
    const activeCookie = (await page.context().cookies()).find(
      (cookie) => cookie.name === 'active-workspace',
    );
    expect(activeCookie?.value).toBe(workspaceId);
    expect(activeCookie?.httpOnly).toBe(true);
    if (process.env.CI) expect(activeCookie?.secure).toBe(true);
    await page.reload();
    await expect(page.getByLabel('Active workspace')).toHaveValue(workspaceId);
    if (process.env.PYTHON_DASHBOARD_READS_ENABLED === 'true') {
      const summary = page.getByRole('region', { name: 'Workspace summary' });
      await expect(summary).toContainText(workspaceName);
      await expect(summary).toContainText('Phase05 E2E Org');
      await expect(
        summary.getByRole('heading', { name: 'Active members' }),
      ).toBeVisible();
      await expect(
        summary.getByRole('heading', { name: 'Recent activity' }),
      ).toBeVisible();
      if (process.env.PYTHON_ORG_ACTIVITY_READS_ENABLED === 'true') {
        const activity = summary.getByRole('article', {
          name: 'Organization activity',
        });
        await expect(activity).toBeVisible();
        await activity.getByLabel('Event category').selectOption('workspace');
        const request = page.waitForResponse(
          (response) =>
            response.url().includes('/api/organizations/') &&
            response.url().includes('/activity?'),
        );
        await activity
          .getByRole('button', { name: 'Load organization activity' })
          .click();
        expect((await request).status()).toBe(200);
        await expect(
          activity.getByText('Organization activity loaded.'),
        ).toBeVisible();
        await page.setViewportSize({ width: 375, height: 812 });
        expect(
          await page.evaluate(
            () => document.documentElement.scrollWidth <= window.innerWidth,
          ),
        ).toBe(true);
      }
    }
    if (process.env.PYTHON_USAGE_READS_ENABLED === 'true') {
      const usage = page.getByRole('article', { name: 'Workspace usage' });
      await expect(usage).toBeVisible();
      const response = page.waitForResponse((result) =>
        result.url().includes('/api/ai/usage?'),
      );
      await usage.getByRole('button', { name: 'Load workspace usage' }).click();
      expect((await response).status()).toBe(200);
      await expect(usage.getByText('Workspace usage loaded.')).toBeVisible();
      await expect(
        usage.getByText('No reservations in this range.'),
      ).toBeVisible();
      await expect(
        usage.getByText('Workspace quota limit: unavailable.'),
      ).toBeVisible();
    }
  });

  test('command palette opens, filters, executes and closes', async ({
    page,
  }) => {
    await login(page);
    await expect(page.getByLabel('Theme')).toBeEnabled();
    const trigger = page.locator('button.command-trigger');
    await expect(
      page.getByRole('button', { name: /Open command palette/ }),
    ).toBeVisible();
    await trigger.click();
    const dialog = page.locator(
      '[role="dialog"][aria-label="Search commands"]',
    );
    await expect(dialog).toBeVisible();
    // The background becomes inert while the modal is open. Query the
    // DOM to assert the retained trigger state, not its accessibility role.
    await expect(trigger).toHaveAttribute('aria-expanded', 'true');
    await expect(page.locator('.app-main')).toHaveAttribute('inert', '');
    const input = page.getByRole('combobox', { name: 'Search commands' });
    await input.fill('Profile');
    await expect(
      dialog.getByRole('option', { name: /Go to Profile/ }),
    ).toBeVisible();
    await dialog.getByRole('option', { name: /Go to Profile/ }).click();
    await expect(page).toHaveURL(/\/app\/profile$/);
    await page.getByRole('button', { name: /Open command palette/ }).click();
    await expect(dialog).toBeVisible();
    await page.keyboard.press('Escape');
    await expect(dialog).toBeHidden();
    await expect(trigger).toHaveAttribute('aria-expanded', 'false');
    await expect(page.locator('.app-main')).not.toHaveAttribute('inert', '');
    await expect(trigger).toBeFocused();
  });

  test('theme persists and notification empty state closes', async ({
    page,
  }) => {
    await login(page);
    await expect(page.getByLabel('Theme')).toBeEnabled();
    await page.getByLabel('Theme').selectOption('dark');
    await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
    await page.reload();
    await expect(page.getByLabel('Theme')).toHaveValue('dark');
    await page.getByRole('button', { name: 'Notifications' }).click();
    const panel = page.getByRole('dialog', { name: 'Notifications' });
    await expect(panel).toContainText("Notifications aren't available yet");
    await page.keyboard.press('Escape');
    await expect(panel).toBeHidden();
  });

  test('mobile drawer Escape restores trigger focus', async ({ page }) => {
    await page.setViewportSize({ width: 375, height: 812 });
    await login(page);
    await expect(page.getByLabel('Theme')).toBeEnabled();
    const trigger = page.getByRole('button', { name: 'Open navigation' });
    await trigger.click();
    await expect(trigger).toHaveAttribute('aria-expanded', 'true');
    const drawer = page.getByRole('dialog', { name: 'Application navigation' });
    await expect(drawer).toBeVisible();
    await expect(
      page.getByRole('button', { name: 'Close navigation' }),
    ).toBeFocused();
    await page.keyboard.press('Escape');
    await expect(drawer).toBeHidden();
    await expect(trigger).toBeFocused();
  });

  test('server sign-out denies protected route afterward', async ({ page }) => {
    await login(page);
    await page.getByRole('button', { name: /Open account menu/ }).click();
    await page.getByRole('menuitem', { name: 'Sign out' }).click();
    await expect(page).toHaveURL(/\/login$/);
    await page.goto('/app');
    await expect(page).toHaveURL(/\/login/);
  });
});
