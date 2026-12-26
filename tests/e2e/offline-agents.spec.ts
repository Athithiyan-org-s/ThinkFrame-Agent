import { test, expect } from '@playwright/test';

test('authenticated durable offline Agent Studio through Python', async ({
  page,
}) => {
  test.skip(
    process.env.PYTHON_OFFLINE_EXECUTION_ENABLED !== 'true',
    'Disposable offline acceptance only',
  );
  await page.goto('/login');
  await expect(page.locator('[data-auth-hydrated="true"]')).toBeVisible();
  await page.getByLabel('Email').fill(process.env.E2E_TEST_EMAIL!);
  await page.getByLabel('Password').fill(process.env.E2E_TEST_PASSWORD!);
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page).toHaveURL(/\/app(?:$|\/)/);
  await page.goto('/app/agents');
  await expect(
    page.getByRole('heading', { name: 'Agent Studio' }),
  ).toBeVisible();
  const title = 'E2E synthetic agent ' + Date.now();
  await page.getByLabel('Agent title').fill(title);
  await page.getByLabel('Instructions').fill('Use short synthetic examples.');
  await page.getByRole('button', { name: 'Create agent', exact: true }).click();
  await expect(
    page.getByRole('heading', { name: title + ' · Version 1' }),
  ).toBeVisible();
  await page.getByLabel('Run objective').fill('Build a fixture');
  await page.getByRole('button', { name: 'Start synthetic agent run' }).click();
  await expect(page.getByText(/Completed 3 steps/)).toBeVisible({
    timeout: 30000,
  });
  await page.reload();
  await page.getByRole('button', { name: title + ' · v1' }).click();
  await expect(page.getByText(/Completed 3 steps/)).toBeVisible();
});
