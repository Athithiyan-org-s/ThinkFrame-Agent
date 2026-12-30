import { expect, test } from '@playwright/test';

test('authenticated durable offline chat and comparison through Python', async ({
  page,
}) => {
  test.skip(
    process.env.PYTHON_OFFLINE_EXECUTION_ENABLED !== 'true',
    'Disposable acceptance only',
  );
  test.setTimeout(90000);
  await page.goto('/login');
  await expect(page.locator('[data-auth-hydrated="true"]')).toBeVisible();
  await page.getByLabel('Email').fill(process.env.E2E_TEST_EMAIL!);
  await page.getByLabel('Password').fill(process.env.E2E_TEST_PASSWORD!);
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page).toHaveURL(/\/app(?:$|\/)/);
  await page.goto('/app/chat');
  await expect(
    page.getByRole('heading', { name: 'Offline chat' }),
  ).toBeVisible();
  await page.getByLabel('Conversation title').fill('Browser durable chat');
  await page.getByRole('button', { name: 'Create conversation' }).click();
  await expect(
    page.getByRole('button', { name: 'Browser durable chat' }),
  ).toBeVisible();
  await page
    .getByLabel('Message', { exact: true })
    .fill('Browser fixture prompt');
  await page.getByRole('button', { name: 'Send message' }).click();
  await expect(
    page.getByText('Status: succeeded', { exact: true }),
  ).toBeVisible({ timeout: 20000 });
  await expect(
    page.getByText(
      'Synthetic alpha: Browser fixture prompt (1 context messages).',
      { exact: true },
    ),
  ).toBeVisible();
  await page.reload();
  await expect(
    page.getByText(
      'Synthetic alpha: Browser fixture prompt (1 context messages).',
      { exact: true },
    ),
  ).toBeVisible();
  await page
    .getByRole('button', { name: 'Regenerate latest response' })
    .click();
  await expect(
    page.getByText('Status: succeeded', { exact: true }),
  ).toHaveCount(2, { timeout: 20000 });
  await page.goto('/app/compare');
  await expect(
    page.getByRole('heading', { name: 'Offline model comparison' }),
  ).toBeVisible();
  await page.getByRole('checkbox', { name: 'fixture/slow' }).check();
  await page
    .getByLabel('Message', { exact: true })
    .fill('Parallel browser fixture');
  await page.getByRole('button', { name: 'Compare models' }).click();
  await page
    .getByRole('button', { name: 'Cancel fixture/slow', exact: true })
    .click();
  await expect(
    page.getByText('Status: succeeded', { exact: true }),
  ).toBeVisible({ timeout: 20000 });
  await expect(
    page.getByText('Lane cancelled.', { exact: true }),
  ).toBeVisible();
  await expect(
    page.getByText(
      'Synthetic alpha: Parallel browser fixture (1 context messages).',
      { exact: true },
    ),
  ).toBeVisible();
  await page.reload();
  await expect(
    page.getByText('Lane cancelled.', { exact: true }),
  ).toBeVisible();
});
