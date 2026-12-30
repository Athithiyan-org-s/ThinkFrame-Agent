import { expect, test } from '@playwright/test';

test('authenticated durable knowledge and memory through Python', async ({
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
  await page.goto('/app/knowledge');
  await expect(
    page.getByRole('heading', { name: 'Knowledge and memory' }),
  ).toBeVisible();
  await page.getByLabel('Document title').fill('Browser knowledge fixture');
  await page
    .getByLabel('Document content')
    .fill('Cerulean quince synthetic evidence.');
  await page.getByRole('button', { name: 'Ingest document' }).click();
  await expect(
    page.getByText('Document queued for local embedding.'),
  ).toBeVisible();
  const document = page
    .getByRole('listitem')
    .filter({ hasText: 'Browser knowledge fixture' });
  await expect
    .poll(
      async () => {
        await page.getByRole('button', { name: 'Refresh library' }).click();
        return await document.textContent();
      },
      { timeout: 25000 },
    )
    .toContain('succeeded');
  await page
    .getByLabel('Search query')
    .fill('Cerulean quince synthetic evidence.');
  await page.getByRole('button', { name: 'Search documents' }).click();
  await expect(
    page
      .getByRole('region', { name: 'Citations' })
      .getByText('Cerulean quince synthetic evidence.', { exact: true }),
  ).toBeVisible();
  await page.getByLabel('Retrieval method').selectOption('vector');
  await page.getByRole('button', { name: 'Search documents' }).click();
  await expect(
    page
      .getByRole('region', { name: 'Citations' })
      .getByText(/revision [0-9a-f]{64}/),
  ).toBeVisible();
  await page
    .getByLabel('Preference', { exact: true })
    .fill('Synthetic memory fixture');
  await page.getByRole('button', { name: 'Remember preference' }).click();
  await expect(
    page.getByText('Synthetic memory fixture', { exact: true }),
  ).toBeVisible();
  await page.reload();
  await expect(
    page.getByText('Synthetic memory fixture', { exact: true }),
  ).toBeVisible();
});
