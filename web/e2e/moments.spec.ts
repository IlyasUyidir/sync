// P9.6, C8.2, P7.13: Home's stamp against the real database functions.
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { expect, test, type Page } from '@playwright/test';
import { callAs, freshCopy, psql, serveBooks } from './support/books';

const ILYAS = ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'] as const;
const AYA = ['aya@sync-demo.ma', 'Aya-demo-2025'] as const;
type State = { id: string; screen: string; clicks: string[]; moment?: { tab: string } };
const STATES = JSON.parse(readFileSync(resolve(import.meta.dirname, '../../design/states.json'), 'utf8')) as State[];

const drafts = (page: Page) => page.getByRole('tab', { name: /^Drafts(?:\s|$)/ });
const submitted = (db: string) => psql(db, `SELECT d.id || ':' || d.version FROM core.draft_entry d WHERE d.status = 'submitted'
  ORDER BY d.submitted_at, d.id;`).split('\n').filter(Boolean);

async function openHome(page: Page, db: string) {
  await page.context().clearCookies();
  await serveBooks(page, db, ...ILYAS);
  await page.goto('/home');
  await expect(drafts(page)).toBeVisible();
}

test('P7-8 a state that validates a draft, then the next state in the list: the second shows the checkpoint\'s data, not the validation', async ({ page }) => {
  const at = STATES.findIndex((s) => s.clicks.some((c) => c.startsWith('Validate')));
  const [state, next] = [STATES[at], STATES[at + 1]];
  if (!state || !next) throw new Error('states.json has no validating state followed by another');
  const first = freshCopy('sync_june_0', state.id);
  await openHome(page, first);
  await page.getByRole('button', { name: 'Validate 2', exact: true }).click();
  await expect(drafts(page)).toContainText('Done');
  expect(submitted(first)).toEqual([]);

  await openHome(page, freshCopy('sync_june_0', next.id));
  await expect(drafts(page)).toContainText('2');
  await expect(drafts(page)).not.toContainText('Done');
});

test('C8.2 Validate approves each draft the board shows with the version it shows; a refusal stops it and shows its sentence and code', async ({ page }) => {
  // all accepted: both drafts posted, the card in sync, one approval per draft
  const db = freshCopy('sync_june_0', 'c8_2_ok');
  const api = await serveBooks(page, db, ...ILYAS);
  await page.context().clearCookies();
  await page.goto('/home');
  await expect(drafts(page)).toBeVisible();
  api.calls.length = 0;
  await page.getByRole('button', { name: 'Validate 2', exact: true }).click();
  await expect(drafts(page)).toContainText('Done');
  expect(api.calls.filter((c) => c === 'draft_approve')).toHaveLength(2);
  expect(submitted(db)).toEqual([]);
  await expect(page.getByRole('alert')).toHaveCount(0);

  // the second draft withdrawn by its maker after the board was read: the first is posted, the second refused as the
  // database says it; the books are in sync then (nothing left to validate), but the refused action plays no moment
  const db2 = freshCopy('sync_june_0', 'c8_2_refused');
  const shown = submitted(db2).map((x) => x.split(':')[0]);
  await openHome(page, db2);
  const r = callAs(db2, AYA, 'core', 'draft_withdraw', { id: shown[1] });
  expect(r.status, r.body).toBe(200);
  await page.getByRole('button', { name: 'Validate 2', exact: true }).click();
  await expect(page.getByRole('alert').locator('small')).toHaveText('SYNC-ECR-10');
  await expect(drafts(page)).toContainText('Done');
  await expect(drafts(page)).not.toHaveClass(/flip/);
  expect(psql(db2, `SELECT string_agg(status::text, ',' ORDER BY array_position('{${shown.join(',')}}'::uuid[], id))
    FROM core.draft_entry WHERE id = ANY('{${shown.join(',')}}'::uuid[]);`)).toBe('posted,draft');
});

test('F9.23 Reconcile opens Bank and Open Inbox opens Inbox, where their tasks are done', async ({ page }) => {
  await openHome(page, freshCopy('sync_june_0', 'f9_23'));
  const panel = (name: string) => page.getByRole('region', { name });
  await page.getByRole('tab', { name: /^Bank(?:\s|$)/ }).click();
  await panel('Bank').locator('.act').click();
  await expect(page).toHaveURL(/\/bank$/);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Bank');
  await page.goBack();
  await page.getByRole('tab', { name: /^Inbox(?:\s|$)/ }).click();
  await panel('Inbox').locator('.act').click();
  await expect(page).toHaveURL(/\/inbox$/);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Inbox');
});
