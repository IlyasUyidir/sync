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

const heading = (page: Page) => page.getByRole('heading', { level: 1 });

const BOOKS = ['Home', 'Inbox', 'Journal', 'Invoices', 'Bank', 'Reports', 'Close'];
const CASES = [
  { who: USERS.aya, items: BOOKS, other: ['/users', '/integrity', '/settings/company'] },
  { who: USERS.ilyas, items: BOOKS, other: ['/logs', '/integrity'] },
  { who: USERS.omar, items: ['Home', 'Journal', 'Invoices', 'Bank', 'TVA', 'Reports', 'Close', 'Audit', 'Integrity'], other: ['/inbox', '/settings/parties', '/users'] },
  { who: USERS.admin, items: ['Home', 'Users', 'Security', 'Technical logs'], other: ['/journal', '/inbox', '/integrity'] },
];

test('F1-1 each role sees exactly its rail items; direct navigation to another role\'s page shows "not allowed"', async ({ page }) => {
  test.setTimeout(90_000); // seven sign-ins and some twenty pages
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

  // P8.6: the guard reads a path as the router does
  await page.context().clearCookies();
  await signIn(page, USERS.admin);
  await page.goto('/Journal');
  await expect(page.getByRole('alert')).toHaveText('Not allowed for your role');
  await page.context().clearCookies();
  await signIn(page, USERS.aya);
  await page.goto('/Settings/company');
  await expect(page.getByRole('alert')).toHaveText('Not allowed for your role');
  await page.goto('/settings/%70arties');
  await expect(heading(page)).toHaveText('Settings');
  await expect(page.getByRole('alert')).toHaveCount(0);
  await page.goto('/users/other'); // no page has it
  await expect(page).toHaveURL(/\/home$/);

  // signed out, a permitted deep link opens after sign-in
  await page.context().clearCookies();
  await page.goto('/Journal');
  await page.getByLabel('Email').fill(USERS.aya[0]);
  await page.getByLabel('Password', { exact: true }).fill(USERS.aya[1]);
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(heading(page)).toHaveText('Journal');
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
  expect([...new Set(api.calls)].sort()).toEqual(['admin_summary', 'audit_page', 'login', 'refresh', 'security_page', 'tech_page', 'users_screen', 'whoami']);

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

/** A call made with a token of the browser's session, as the app makes it (the refresh gives the token). */
async function call(page: Page, name: string, args: Record<string, unknown>): Promise<number> {
  return page.evaluate(async ([n, a]) => {
    const h = { 'Content-Type': 'application/json', 'Content-Profile': 'core', 'Sync-Client': 'web' };
    const t = await (await fetch('/api/rpc/refresh', { method: 'POST', body: '{}', headers: h })).json() as { access_token: string };
    const r = await fetch(`/api/rpc/${n}`, { method: 'POST', body: JSON.stringify(a), headers: { ...h, Authorization: `Bearer ${t.access_token}` } });
    return r.status;
  }, [name, args] as const);
}

test('F9.5, F9.6 the summaries show each job\'s last success, an object without id, and whole ids at any width', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f9_5');
  psql(db, `INSERT INTO ops.job_run (job, started_at, finished_at, status) VALUES
    ('backup', '2025-06-27 01:00+00', '2025-06-27 01:05+00', 'ok'),
    ('backup', '2025-06-28 01:00+00', '2025-06-28 01:05+00', 'failed'),
    ('restore_test', '2025-06-26 01:00+00', '2025-06-26 01:07+00', 'ok');
    INSERT INTO ops.job_run (job, started_at) VALUES ('restore_test', now());`);
  const draft = psql(db, `SELECT d.id FROM core.draft_entry d JOIN core.app_user u ON u.id = d.created_by
    WHERE u.email = '${USERS.aya[0]}' AND d.status = 'draft' LIMIT 1;`);
  await serveApi(page, db);

  await signIn(page, USERS.admin);
  const tile = (name: string) => page.locator('.tile').filter({ has: page.getByText(name, { exact: true }) });
  await expect(tile('Backup')).toContainText('Failed');
  await expect(tile('Backup')).toContainText('27/06/2025 02:05'); // F9.6: the last success
  await expect(tile('Restore test')).toContainText('Running');
  await expect(tile('Restore test')).toContainText('26/06/2025 02:07');
  // G4.1: an existing email is refused, and the refusal is audited with no object id
  expect(await call(page, 'user_create', { email: USERS.aya[0], full_name: 'Aya Baha', role: 'accountant', temp_password: 'Temporary-pass-1' })).toBe(409);

  await page.context().clearCookies();
  await signIn(page, USERS.aya);
  expect(await call(page, 'draft_discard', { id: draft })).toBe(200);

  await page.context().clearCookies();
  await signIn(page, USERS.omar);
  const refused = page.locator('.event').filter({ hasText: 'Refused' });
  await expect(refused.locator('.event-object')).toHaveText('app_user');
  for (const [w, h] of [[1440, 900], [760, 900], [390, 844]] as const) {
    await page.setViewportSize({ width: w, height: h });
    const object = page.locator('.event').filter({ hasText: 'Draft discarded' }).locator('.event-object');
    await expect(object).toHaveText(`draft_entry ${draft}`);
    const fits = await object.evaluate((e) => e.scrollWidth <= e.clientWidth && e.clientWidth > 0);
    expect(fits, `the whole id shows at ${w}`).toBe(true);
    expect(await page.evaluate(() => document.documentElement.scrollWidth), `no sideways scroll at ${w}`).toBeLessThanOrEqual(w);
  }
});
