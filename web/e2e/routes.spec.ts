// P8.6, F1.6 to F1.10, F1.13, F1.23: each role's rail and pages, against the real database functions.
import { expect, test, type Page } from '@playwright/test';
import { freshCopy, psql, serveApi } from './support/books';

const USERS = {
  aya: ['aya@sync-demo.ma', 'Aya-demo-2025'],
  ilyas: ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'],
  omar: ['omar@sync-demo.ma', 'Omar-demo-2025'],
  admin: ['admin@sync-demo.ma', 'Admin-demo-2025'],
} as const;

async function signIn(page: Page, [email, password]: readonly [string, string]) {
  await page.goto('/');
  await page.getByLabel('Email').fill(email);
  await page.getByLabel('Password', { exact: true }).fill(password);
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('navigation', { name: 'Screens' })).toBeVisible();
}

const rail = (page: Page) => page.getByRole('navigation', { name: 'Screens' }).getByRole('link')
  .evaluateAll((links) => links.map((a) => a.getAttribute('aria-label')));

const BOOKS = ['Home', 'Inbox', 'Journal', 'Invoices', 'Bank', 'Reports', 'Close'];
const CASES = [
  { who: USERS.aya, items: BOOKS, other: ['/users', '/integrity', '/settings/company'] },
  { who: USERS.ilyas, items: BOOKS, other: ['/logs', '/integrity'] },
  { who: USERS.omar, items: ['Home', 'Journal', 'Invoices', 'Bank', 'TVA', 'Reports', 'Close', 'Audit', 'Integrity'], other: ['/inbox', '/settings/parties', '/users'] },
  { who: USERS.admin, items: ['Home', 'Users', 'Security', 'Technical logs'], other: ['/journal', '/inbox', '/integrity'] },
];

test('F1-1 each role sees exactly its rail items; direct navigation to another role\'s page shows "not allowed"', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f1_1');
  await serveApi(page, db);
  for (const c of CASES) {
    await page.context().clearCookies();
    await signIn(page, c.who);
    expect(await rail(page)).toEqual(c.items);
    for (const path of c.other) {
      await page.goto(path);
      await expect(page.getByRole('alert')).toHaveText('Not allowed for your role');
      expect(await rail(page)).toEqual(c.items); // still the role's own rail
    }
  }
});

test('F1-4 sysadmin pages never call a books endpoint; the auditor\'s Home reads only its summary', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f1_4');
  const api = await serveApi(page, db);
  await signIn(page, USERS.admin);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('June');
  for (const item of ['Users', 'Security', 'Technical logs', 'Home']) {
    await page.getByRole('navigation', { name: 'Screens' }).getByRole('link', { name: item }).click();
    await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
    await expect(page.locator('.period')).toHaveCount(0); // F1.23: no period of the books on a sysadmin page
  }
  await page.goto('/audit');
  await page.waitForLoadState('networkidle');
  expect([...new Set(api.calls)].sort()).toEqual(['admin_summary', 'login', 'refresh', 'whoami']);

  await page.context().clearCookies();
  api.calls.length = 0;
  await signIn(page, USERS.omar);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('June');
  await page.waitForLoadState('networkidle');
  expect([...new Set(api.calls)].sort()).toEqual(['auditor_summary', 'login', 'refresh', 'whoami']);
});

test('F1.13 a page the database refuses shows its sentence and code, in the shell', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f1_13');
  // this copy's summary refuses as a role check would (F9.8)
  psql(db, `CREATE OR REPLACE FUNCTION home.admin_summary() RETURNS json LANGUAGE plpgsql STABLE AS $$
BEGIN RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01'; END $$;`);
  await serveApi(page, db);
  await signIn(page, USERS.admin);
  await expect(page.getByRole('alert')).toHaveText('Not allowed for your role' + 'SYNC-PERM-01');
  expect(await rail(page)).toEqual(['Home', 'Users', 'Security', 'Technical logs']);
});
