import { expect, test } from '@playwright/test';

test('workspace read parity through the authenticated browser', async ({
  page,
}) => {
  const email = process.env.E2E_TEST_EMAIL;
  const password = process.env.E2E_TEST_PASSWORD;
  if (!email || !password)
    throw new Error('Disposable E2E credentials are missing.');
  await page.goto('/login');
  await expect(page.locator('[data-auth-hydrated="true"]')).toBeVisible();
  await page.getByLabel('Email').fill(email);
  await page.getByLabel('Password').fill(password);
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page).toHaveURL(/\/app(?:$|\/)/);
  await expect(page.locator('[data-app-shell-hydrated="true"]')).toBeVisible();

  const result = await page.evaluate(async () => {
    const get = async (path: string) => {
      const response = await fetch(path, { cache: 'no-store' });
      return { status: response.status, data: await response.json() };
    };
    const list = await get('/api/workspaces');
    const owned = list.data.workspaces.find(
      (row: { role: string; workspaces: { kind: string } | null }) =>
        row.role === 'owner' && row.workspaces?.kind === 'personal',
    );
    if (!owned) throw new Error('Synthetic personal workspace unavailable');
    const path = '/api/workspaces/' + owned.workspace_id;
    const detail = await get(path);
    const members = await get(path + '/members');
    const missing = '/api/workspaces/ffffffff-ffff-4fff-8fff-ffffffffffff';
    return {
      list: list.status,
      workspaceId: owned.workspace_id,
      detail,
      members,
      missing: (await get(missing)).status,
      denied: (await get(missing + '/members')).status,
    };
  });

  expect(result.list).toBe(200);
  expect(result.detail.status).toBe(200);
  expect(result.detail.data.workspace.id).toBe(result.workspaceId);
  expect(result.detail.data.workspace.kind).toBe('personal');
  expect(result.detail.data.organization).toBeNull();
  expect(result.members.status).toBe(200);
  expect(result.members.data.members).toEqual(
    expect.arrayContaining([
      expect.objectContaining({ role: 'owner', status: 'active' }),
    ]),
  );
  expect(result.missing).toBe(404);
  expect(result.denied).toBe(403);
});
