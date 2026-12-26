import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { expect, test, type Page } from '@playwright/test';

const email = process.env.E2E_TEST_EMAIL;
const password = process.env.E2E_TEST_PASSWORD;
const recipientEmail = process.env.E2E_RECIPIENT_EMAIL;
const recipientPassword = process.env.E2E_RECIPIENT_PASSWORD;

function localFixtureConfig() {
  const origin = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (
    !origin ||
    !['http://127.0.0.1:55433', 'http://localhost:55433'].includes(origin) ||
    !key ||
    email !== 'phase05-e2e@example.test' ||
    recipientEmail !== 'phase04-recipient@example.test' ||
    !password ||
    !recipientPassword
  ) {
    throw new Error('Disposable two-account local fixture is required.');
  }
  return { origin, key, email, password, recipientEmail, recipientPassword };
}

async function login(page: Page, userEmail: string, userPassword: string) {
  await page.goto('/login');
  await expect(page.locator('[data-auth-hydrated="true"]')).toBeVisible();
  await page.getByLabel('Email').fill(userEmail);
  await page.getByLabel('Password').fill(userPassword);
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page).toHaveURL(/\/app(?:$|\/)/);
  await expect(page.locator('[data-app-shell-hydrated="true"]')).toBeVisible();
}

async function browserRequest(
  page: Page,
  path: string,
  method = 'GET',
  payload?: object,
) {
  return page.evaluate(
    async ({ path, method, payload }) => {
      const response = await fetch(path, {
        method,
        credentials: 'same-origin',
        cache: 'no-store',
        ...(payload
          ? {
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify(payload),
            }
          : {}),
      });
      return { status: response.status, body: await response.json() };
    },
    { path, method, payload },
  );
}

function digest(token: string) {
  return createHash('sha256').update(token).digest('hex');
}

test('two-account invitation, token rotation and membership lifecycle', async ({
  page,
  browser,
}) => {
  test.setTimeout(90000);
  const config = localFixtureConfig();

  // Seed email-delivery-independent invitation fixtures as the authenticated
  // owner through the real Data API. No service key or production bypass is
  // used, and the application still fails closed without its email provider.
  const sessionResponse = await fetch(
    config.origin + '/auth/v1/token?grant_type=password',
    {
      method: 'POST',
      redirect: 'error',
      headers: {
        apikey: config.key,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ email: config.email, password: config.password }),
    },
  );
  expect(sessionResponse.status).toBe(200);
  const session = await sessionResponse.json();
  if (
    typeof session.access_token !== 'string' ||
    typeof session.user?.id !== 'string'
  ) {
    throw new Error('Invalid disposable owner session.');
  }
  const ownerId = session.user.id;
  async function dataRequest(path: string, method: string, body: object) {
    const response = await fetch(config.origin + '/rest/v1/' + path, {
      method,
      redirect: 'error',
      headers: {
        apikey: config.key,
        Authorization: 'Bearer ' + session.access_token,
        'Content-Type': 'application/json',
        Prefer: 'return=representation',
      },
      body: JSON.stringify(body),
    });
    return response;
  }

  await login(page, config.email, config.password);
  const suffix = randomUUID().slice(0, 12);
  const created = await browserRequest(page, '/api/workspaces', 'POST', {
    name: 'Phase 04 test organization',
    slug: 'phase04-' + suffix,
    workspaceName: 'Phase 04 disposable workspace',
  });
  expect(created.status).toBe(201);
  const workspaceId = created.body.workspaceId;
  expect(typeof workspaceId).toBe('string');
  const workspacePath = '/api/workspaces/' + workspaceId;
  const teamPath = '/app/workspaces/' + workspaceId + '/team';

  const renamed = await browserRequest(page, workspacePath, 'PATCH', {
    workspaceName: 'Phase 04 renamed workspace',
    organizationName: 'Phase 04 renamed organization',
    organizationSlug: 'phase04-renamed-' + suffix,
  });
  expect(renamed.status).toBe(200);
  expect(renamed.body.workspaceId).toBe(workspaceId);
  const settings = await browserRequest(page, workspacePath);
  expect(settings.body.workspace.name).toBe('Phase 04 renamed workspace');
  expect(settings.body.organization.slug).toBe('phase04-renamed-' + suffix);

  const activityEnabled = process.env.PYTHON_ACTIVITY_READS_ENABLED === 'true';
  const activityPath = workspacePath + '/activity';
  const activity = await browserRequest(page, activityPath + '?limit=1');
  if (activityEnabled) {
    expect(activity.status).toBe(200);
    expect(activity.body.events).toHaveLength(1);
    expect(activity.body.events[0].workspace_id).toBe(workspaceId);
    expect(activity.body.events[0]).not.toHaveProperty('metadata');
    expect(activity.body.next_cursor).not.toBeNull();
    const cursor = activity.body.next_cursor;
    const nextQuery = new URLSearchParams({
      limit: '1',
      before_id: cursor.id,
      before_created_at: cursor.created_at,
    });
    const next = await browserRequest(page, activityPath + '?' + nextQuery);
    expect(next.status).toBe(200);
    expect(next.body.events).toHaveLength(1);
    expect(next.body.events[0].id).not.toBe(activity.body.events[0].id);
  } else {
    expect(activity.status).toBe(404);
  }

  const orgActivityEnabled =
    process.env.PYTHON_ORG_ACTIVITY_READS_ENABLED === 'true';
  const orgPath = '/api/organizations/' + settings.body.organization.id + '/activity';
  const orgQuery = new URLSearchParams({
    workspace_id: workspaceId,
    from_created_at: new Date(Date.now() - 86400000).toISOString(),
    to_created_at: new Date(Date.now() + 86400000).toISOString(),
    limit: '1',
  });
  const orgRequest = orgPath + '?' + orgQuery;
  const orgPage = await browserRequest(page, orgRequest);
  if (orgActivityEnabled) {
    expect(orgPage.status).toBe(200);
    expect(orgPage.body.events).toHaveLength(1);
    expect(orgPage.body.events[0].workspace_id).toBe(workspaceId);
    expect(orgPage.body.events[0]).not.toHaveProperty('metadata');
    expect(orgPage.body.next_cursor).not.toBeNull();
    const next = new URLSearchParams(orgQuery);
    next.set('before_id', orgPage.body.next_cursor.id);
    next.set('before_created_at', orgPage.body.next_cursor.created_at);
    const second = await browserRequest(page, orgPath + '?' + next);
    expect(second.status).toBe(200);
    expect(second.body.events).toHaveLength(1);
    expect(second.body.events[0].id).not.toBe(orgPage.body.events[0].id);
    const wrong = new URLSearchParams(orgQuery);
    wrong.set('workspace_id', 'ffffffff-ffff-4fff-8fff-ffffffffffff');
    expect((await browserRequest(page, orgPath + '?' + wrong)).status).toBe(403);
  } else {
    expect(orgPage.status).toBe(404);
  }

  const usageEnabled = process.env.PYTHON_USAGE_READS_ENABLED === 'true';
  const usageQuery = new URLSearchParams({
    workspaceId,
    organizationId: settings.body.organization.id,
    from: new Date(Date.now() - 86400000).toISOString(),
    to: new Date(Date.now() + 86400000).toISOString(),
  });
  const usageRequest = '/api/ai/usage?' + usageQuery;
  const usageResponse = await browserRequest(page, usageRequest);
  if (usageEnabled) {
    expect(usageResponse.status).toBe(200);
    expect(usageResponse.body.data.workspace_id).toBe(workspaceId);
    expect(usageResponse.body.data.counts.total).toBe(0);
    expect(usageResponse.body.data.settled_usage).toBeNull();
    expect(usageResponse.body.data.quota_limit).toBeNull();
    expect(usageResponse.body.data.history).toEqual([]);
  } else {
    expect(usageResponse.status).toBe(404);
  }

  async function seedInvitation() {
    const token = randomBytes(32).toString('base64url');
    const response = await dataRequest('invitations?select=id', 'POST', {
      workspace_id: workspaceId,
      invited_email: config.recipientEmail,
      invited_by: ownerId,
      role: 'member',
      token_hash: digest(token),
      expires_at: new Date(Date.now() + 3600000).toISOString(),
    });
    expect(response.status).toBe(201);
    const rows = await response.json();
    if (typeof rows[0]?.id !== 'string')
      throw new Error('Invitation fixture was not created.');
    return { id: rows[0].id as string, token };
  }

  const recipientContext = await browser.newContext();
  try {
    const recipient = await recipientContext.newPage();
    await login(recipient, config.recipientEmail, config.recipientPassword);
    expect((await browserRequest(recipient, workspacePath)).status).toBe(404);

    if (activityEnabled)
      expect((await browserRequest(recipient, activityPath)).status).toBe(403);
    if (orgActivityEnabled)
      expect((await browserRequest(recipient, orgRequest)).status).toBe(403);
    if (usageEnabled)
      expect((await browserRequest(recipient, usageRequest)).status).toBe(403);

    const invitation = await seedInvitation();
    const rotatedToken = randomBytes(32).toString('base64url');
    const rotate = (token: string) =>
      dataRequest('rpc/resend_workspace_invitation', 'POST', {
        p_invitation_id: invitation.id,
        p_token_hash: digest(token),
        p_expires_at: new Date(Date.now() + 3600000).toISOString(),
      });
    expect((await rotate(rotatedToken)).status).toBe(200);
    const cooldown = await rotate(randomBytes(32).toString('base64url'));
    expect(cooldown.ok).toBe(false);
    expect((await cooldown.json()).code).toBe('P0001');

    // The previous token and a token used by the wrong account are rejected.
    expect(
      (
        await browserRequest(recipient, '/api/invitations/accept', 'POST', {
          token: invitation.token,
        })
      ).status,
    ).toBe(400);
    expect(
      (
        await browserRequest(page, '/api/invitations/accept', 'POST', {
          token: rotatedToken,
        })
      ).status,
    ).toBe(400);

    await recipient.goto('/invite/accept?token=' + rotatedToken);
    await recipient.getByRole('button', { name: 'Accept invitation' }).click();
    await expect(recipient).toHaveURL(/\/app$/);
    expect((await browserRequest(recipient, workspacePath)).status).toBe(200);
    expect(
      (await browserRequest(recipient, workspacePath + '/members')).status,
    ).toBe(403);

    if (activityEnabled)
      expect((await browserRequest(recipient, activityPath)).status).toBe(403);
    if (orgActivityEnabled)
      expect((await browserRequest(recipient, orgRequest)).status).toBe(403);
    if (usageEnabled)
      expect((await browserRequest(recipient, usageRequest)).status).toBe(403);

    const duplicate = await seedInvitation();
    const conflict = await browserRequest(
      recipient,
      '/api/invitations/accept',
      'POST',
      { token: duplicate.token },
    );
    expect(conflict.status).toBe(409);
    expect(conflict.body.code).toBe('WORKSPACE_MEMBERSHIP_EXISTS');

    await page.goto(teamPath);
    await expect(page.getByRole('heading', { name: 'Members' })).toBeVisible();
    const ownerRole = page.getByLabel('Role ' + ownerId, { exact: true });
    await expect(ownerRole).toHaveValue('owner');
    await expect(ownerRole).toBeDisabled();

    const memberRow = page
      .locator('.workspace-row')
      .filter({ has: page.getByRole('combobox') })
      .filter({ hasNot: ownerRole });
    // The pending invitation has no select, so this is the one new member.
    await expect(memberRow).toHaveCount(1);
    const role = memberRow.getByRole('combobox');
    await expect(role).toHaveValue('member');
    await role.selectOption('viewer');
    await expect(page.getByRole('status')).toHaveText('Member role updated.');
    await expect(role).toHaveValue('viewer');

    const pending = page
      .locator('.workspace-row')
      .filter({ hasText: config.recipientEmail });
    await expect(pending).toHaveCount(1);
    page.once('dialog', (dialog) => dialog.accept());
    await pending.getByRole('button', { name: 'Revoke' }).click();
    await expect(page.getByRole('status')).toHaveText('Invitation revoked.');
    await expect(pending).toHaveCount(0);

    page.once('dialog', (dialog) => dialog.accept());
    await memberRow.getByRole('button', { name: 'Remove' }).click();
    await expect(page.getByRole('status')).toHaveText('Member removed.');
    await expect(memberRow).toHaveCount(0);
    expect((await browserRequest(recipient, workspacePath)).status).toBe(404);
    if (orgActivityEnabled)
      expect((await browserRequest(recipient, orgRequest)).status).toBe(403);
    if (usageEnabled)
      expect((await browserRequest(recipient, usageRequest)).status).toBe(403);

    const decline = await seedInvitation();
    await recipient.goto('/invite/accept?token=' + decline.token);
    await recipient.getByRole('button', { name: 'Decline invitation' }).click();
    await expect(recipient.getByRole('status')).toHaveText(
      'Invitation declined.',
    );
    await page.reload();
    await expect(
      page.getByText('There are no pending invitations.'),
    ).toBeVisible();
    expect((await browserRequest(recipient, workspacePath)).status).toBe(404);
  } finally {
    await recipientContext.close();
  }
});

test('profile avatar upload, replacement and removal on disposable storage', async ({
  page,
}) => {
  test.setTimeout(60000);
  const config = localFixtureConfig();
  await login(page, config.email, config.password);
  await page.goto('/app/profile');
  const upload = page.getByLabel('Upload avatar');
  await expect(upload).toBeEnabled();

  const png = Buffer.from(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l9sAAAAASUVORK5CYII=',
    'base64',
  );
  async function uploadAvatar(name: string) {
    const response = page.waitForResponse(
      (result) =>
        result.url().endsWith('/api/profile/avatar') &&
        result.request().method() === 'POST',
    );
    await upload.setInputFiles({ name, mimeType: 'image/png', buffer: png });
    const result = await response;
    expect(result.status()).toBe(200);
    const data = await result.json();
    expect(data.cleanupPending).toBe(false);
    await expect(page.getByRole('status')).toHaveText('Avatar uploaded.');
    return data.avatarPath as string;
  }
  const first = await uploadAvatar('first.png');
  const second = await uploadAvatar('replacement.png');
  expect(first).not.toBe(second);
  const preview = await browserRequest(page, '/api/profile/avatar');
  expect(preview.status).toBe(200);
  expect(typeof preview.body.signedUrl).toBe('string');

  // Exercise the real server-side worker, Data API and Storage, not a mock.
  // Use only disposable credentials and never expose the worker secret to
  // page.evaluate, browser requests, screenshots or Playwright traces.
  const cleanupSecret = process.env.AVATAR_CLEANUP_SECRET;
  if (
    !cleanupSecret ||
    cleanupSecret.length < 32 ||
    process.env.NEXT_PUBLIC_APP_URL !== 'http://127.0.0.1:3000'
  ) {
    throw new Error('Disposable local cleanup worker configuration required.');
  }
  const tokenResponse = await fetch(
    config.origin + '/auth/v1/token?grant_type=password',
    {
      method: 'POST',
      redirect: 'error',
      headers: {
        apikey: config.key,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        email: config.email,
        password: config.password,
      }),
    },
  );
  expect(tokenResponse.status).toBe(200);
  const session = await tokenResponse.json();
  if (
    typeof session.access_token !== 'string' ||
    typeof session.user?.id !== 'string' ||
    !/^[0-9a-f-]{36}$/.test(session.user.id)
  ) {
    throw new Error('Invalid disposable owner session.');
  }
  const ownerId = session.user.id as string;
  expect(second.startsWith(ownerId + '/')).toBe(true);
  const stagedName = randomUUID() + '.png';
  const stagedPath = ownerId + '/' + stagedName;
  const ownerHeaders = {
    apikey: config.key,
    Authorization: 'Bearer ' + session.access_token,
  };

  async function avatarRpc(name: string, path: string) {
    const response = await fetch(config.origin + '/rest/v1/rpc/' + name, {
      method: 'POST',
      redirect: 'error',
      headers: { ...ownerHeaders, 'Content-Type': 'application/json' },
      body: JSON.stringify({ p_path: path }),
    });
    expect(response.status).toBe(200);
    return response.json();
  }

  async function objectExists(name: string) {
    const response = await fetch(
      config.origin + '/storage/v1/object/list/profile-avatars',
      {
        method: 'POST',
        redirect: 'error',
        headers: { ...ownerHeaders, 'Content-Type': 'application/json' },
        body: JSON.stringify({ prefix: ownerId, search: name, limit: 10 }),
      },
    );
    expect(response.status).toBe(200);
    const rows = await response.json();
    if (!Array.isArray(rows)) throw new Error('Invalid Storage list response.');
    return rows.some((row: { name?: string }) => row.name === name);
  }

  expect(await avatarRpc('reserve_profile_avatar', stagedPath)).toBe(true);
  const stagedUpload = await fetch(
    config.origin + '/storage/v1/object/profile-avatars/' + stagedPath,
    {
      method: 'POST',
      redirect: 'error',
      headers: {
        ...ownerHeaders,
        'Content-Type': 'image/png',
        'x-upsert': 'false',
      },
      body: new Uint8Array(png),
    },
  );
  expect(stagedUpload.ok).toBe(true);
  expect(await objectExists(stagedName)).toBe(true);

  // Simulate a detached object whose immediate cleanup never ran.
  expect(await avatarRpc('retire_profile_avatar', stagedPath)).toBe(true);
  expect(await avatarRpc('retire_profile_avatar', second)).toBe(false);

  const workerUrl = 'http://127.0.0.1:3000/api/internal/avatar-cleanup';
  async function runCleanup(secret?: string) {
    return fetch(workerUrl, {
      method: 'POST',
      redirect: 'error',
      headers: secret ? { Authorization: 'Bearer ' + secret } : {},
    });
  }
  expect((await runCleanup()).status).toBe(401);
  expect(await objectExists(stagedName)).toBe(true);
  const cleanup = await runCleanup(cleanupSecret);
  expect(cleanup.status).toBe(200);
  expect(await cleanup.json()).toEqual({
    claimed: 1,
    completed: 1,
    pending: 0,
  });
  expect(await objectExists(stagedName)).toBe(false);
  expect(await objectExists(second.slice(ownerId.length + 1))).toBe(true);
  const repeated = await runCleanup(cleanupSecret);
  expect(repeated.status).toBe(200);
  expect(await repeated.json()).toEqual({
    claimed: 0,
    completed: 0,
    pending: 0,
  });
  const preserved = await browserRequest(page, '/api/profile/avatar');
  expect(preserved.status).toBe(200);
  expect(typeof preserved.body.signedUrl).toBe('string');

  page.once('dialog', (dialog) => dialog.accept());
  await page.getByRole('button', { name: 'Remove avatar' }).click();
  await expect(page.getByRole('status')).toHaveText('Avatar removed.');
  const removed = await browserRequest(page, '/api/profile/avatar');
  expect(removed.status).toBe(200);
  expect(removed.body.signedUrl).toBeNull();
});
