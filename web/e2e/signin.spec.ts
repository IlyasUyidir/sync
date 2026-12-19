// F1.1 to F1.5, P8.5: signing in, staying signed in, refreshing and being signed out, against the real database functions.
import { expect, test, type Page } from '@playwright/test';
import { freshCopy, psql, serveApi } from './support/books';

const ILYAS = ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'] as const;
const AYA = ['aya@sync-demo.ma', 'Aya-demo-2025'] as const;

async function signIn(page: Page, [email, password]: readonly [string, string]) {
  await page.getByLabel('Email').fill(email);
  await page.getByLabel('Password', { exact: true }).fill(password);
  await page.getByRole('button', { name: 'Sign in' }).click();
}

const home = (page: Page) => expect(page.getByRole('tab').first()).toBeVisible();
const signInPage = (page: Page) => expect(page.getByRole('form', { name: 'Sign in' })).toBeVisible();

test.beforeEach(async ({ context }) => {
  await context.clearCookies();
});

test('F1-2 a refusal shows its sentence and code; after a reload the user is still signed in, and no storage holds a token', async ({ page }) => {
  await serveApi(page, freshCopy('sync_june_0', 'f1_2'));
  await page.goto('/home');
  await signInPage(page);
  await signIn(page, [ILYAS[0], 'Wrong-password-1']);
  // G6.2: the sentence as is, the code in small text
  await expect(page.getByRole('alert')).toHaveText('Email or password is wrong' + 'SYNC-AUTH-01');
  await expect(page.locator('.said small')).toHaveText('SYNC-AUTH-01');
  await signIn(page, ILYAS);
  await home(page);
  expect(new URL(page.url()).pathname).toBe('/home');
  await page.reload();
  await home(page);
  const stored = await page.evaluate(() => [JSON.stringify({ ...localStorage }), JSON.stringify({ ...sessionStorage })]);
  expect(stored).toEqual(['{}', '{}']);
  // F1.2: the refresh token is the httpOnly cookie, out of the page's reach
  expect(await page.evaluate(() => document.cookie)).toBe('');
});

test('P8-3 an expired access token → one refresh and the call repeated once; a revoked session → the sign-in page with its reason', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'p8_3');
  const api = await serveApi(page, db);
  await page.clock.install();
  await page.goto('/');
  await signIn(page, ILYAS);
  await home(page);

  api.expireNext();
  api.calls.length = 0;
  await page.reload();
  await home(page);
  expect(api.calls.slice(0, 4)).toEqual(['refresh', 'whoami', 'refresh', 'whoami']);
  expect(api.calls.filter((c) => c === 'refresh')).toHaveLength(2);

  psql(db, `UPDATE core.session SET revoked_at = now(), revoked_reason = 'admin' WHERE revoked_at IS NULL;`);
  await page.clock.fastForward('09:30');
  await signInPage(page);
  await expect(page.getByRole('alert')).toHaveText('Refresh refused (expired, idle, reused)' + 'SYNC-AUTH-04');
});

test('F1-3 30 minutes without activity → signed out with the reason shown, and a reload does not resume the session', async ({ page }) => {
  await serveApi(page, freshCopy('sync_june_0', 'f1_3'));
  await page.clock.install();
  await page.goto('/');
  await signIn(page, ILYAS);
  await home(page);
  // the user acted at sign-in: refreshes at 9, 18 and 27 minutes; at 30 the last action is too old, though the token runs to 37
  for (let m = 0; m < 5; m++) {
    await page.clock.fastForward('05:00');
    await page.waitForLoadState('networkidle');
  }
  await page.clock.fastForward('04:00');
  await page.waitForLoadState('networkidle');
  await home(page); // 29 minutes
  await page.clock.fastForward('01:00');
  await signInPage(page);
  await expect(page.getByRole('alert')).toHaveText('Signed out after 30 minutes without activity');
  await page.waitForLoadState('networkidle');
  await page.reload();
  await signInPage(page); // C1.34: the session ended on the server too
});

test('F1-8 signing in as another user in tab B → tab A shows "Signed in as someone else in this browser"', async ({ page, context }) => {
  const db = freshCopy('sync_june_0', 'f1_8');
  await serveApi(page, db);
  await page.goto('/');
  await signIn(page, AYA);
  await home(page);

  const b = await context.newPage();
  await serveApi(b, db);
  await b.goto('/');
  await home(b); // the same browser, the same session
  await page.getByRole('button', { name: /^Account menu/ }).click();
  await page.getByRole('menuitem', { name: 'Sign out' }).click();
  await signInPage(page);
  await signInPage(b); // signed out everywhere: the session is gone
  await expect(b.getByRole('alert')).toHaveCount(0);

  await page.reload();
  await signInPage(page); // F1.3: no session left to resume
  await signIn(b, AYA);
  await home(b);
  await signIn(page, ILYAS);
  await home(page);
  await signInPage(b);
  await expect(b.getByRole('alert')).toHaveText('Signed in as someone else in this browser');
  // F1.5, F1.3: a reload starts tab B in the browser's current session
  await b.reload();
  await home(b);
  await expect(b.getByRole('button', { name: /^Account menu, Ilyas,/ })).toBeVisible();
});

test('F1.1 a temporary password is changed first, then the screen opens', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f1_1');
  psql(db, `UPDATE core.app_user SET must_change_password = true WHERE email = '${AYA[0]}';`);
  await serveApi(page, db);
  await page.goto('/');
  await signIn(page, AYA);
  const change = page.getByRole('form', { name: 'Change your password' });
  await expect(change).toBeVisible();
  await page.getByLabel('Current password').fill(AYA[1]);
  await page.getByLabel(/^New password/).fill('short');
  await page.getByRole('button', { name: 'Change password' }).click();
  // C1.2: the database decides, and its sentence shows
  await expect(page.getByRole('alert')).toHaveText('Password must be 12 to 72 bytes and differ from the email' + 'SYNC-AUTH-06');
  await expect(change).toBeVisible();
  // 11 characters, 18 bytes: a length the database accepts
  await page.getByLabel(/^New password/).fill('Ééééé-été-1');
  await page.getByRole('button', { name: 'Change password' }).click();
  await home(page);
});

test('C1.22 the api stand-in passes the request as sent: no Sync-Client header → refresh refused; a function the role lacks → 403', async ({ page }) => {
  await serveApi(page, freshCopy('sync_june_0', 'c1_22'));
  await page.goto('/');
  await signIn(page, ILYAS);
  await home(page);
  const [bare, granted, denied] = await page.evaluate(async () => {
    const post = (name: string, headers: Record<string, string>, args = {}) => fetch(`/api/rpc/${name}`, {
      method: 'POST', body: JSON.stringify(args), headers: { 'Content-Type': 'application/json', 'Content-Profile': 'core', ...headers },
    });
    const bare = await post('refresh', {});
    const granted = await post('refresh', { 'Sync-Client': 'web' });
    const { access_token: t } = await granted.json() as { access_token: string };
    const denied = await post('user_create', { Authorization: `Bearer ${t}` },
      { email: 'new@sync-demo.ma', full_name: 'New User', role: 'accountant', temp_password: 'Temporary-pass-1' });
    return [[bare.status, (await bare.json() as { hint: string }).hint], granted.status, denied.status];
  });
  expect(bare).toEqual([401, 'SYNC-AUTH-04']);
  expect(granted).toBe(200);
  expect(denied).toBe(403); // F9.8: 42501 is 403 for a signed-in role
});
