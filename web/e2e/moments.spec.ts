// P9.6, C8.2, P7.13: Home's stamp against the real database functions.
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { expect, test, type Page } from '@playwright/test';
import { callAs, freshCopy, psql, serveBooks, type Api } from './support/books';

const ILYAS = ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'] as const;
const AYA = ['aya@sync-demo.ma', 'Aya-demo-2025'] as const;
type State = { id: string; screen: string; clicks: string[]; moment?: { tab: string } };
const STATES = JSON.parse(readFileSync(resolve(import.meta.dirname, '../../design/states.json'), 'utf8')) as State[];

const drafts = (page: Page) => page.getByRole('tab', { name: /^Drafts(?:\s|$)/ });
const submitted = (db: string) => psql(db, `SELECT d.id || ':' || d.version FROM core.draft_entry d WHERE d.status = 'submitted'
  ORDER BY d.submitted_at, d.id;`).split('\n').filter(Boolean);

async function openHome(page: Page, db: string): Promise<Api> {
  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  const api = await serveBooks(page, db, ...ILYAS);
  await page.goto('/home');
  await expect(drafts(page)).toBeVisible();
  return api;
}

const ECR_09 = 'This draft changed since you opened it; reload it';
const ECR_10 = 'Wrong state for this action (e.g. already validated)';
/** The draft rows of the last board Home read, and the approvals it sent, as `id:version`, in order. */
const boardRows = (api: Api) => (JSON.parse(api.requests.filter((r) => r.fn === 'board').at(-1)?.body ?? '{}') as
  { drafts: { rows: { draft_id: string; version: number }[] } }).drafts.rows.map((r) => `${r.draft_id}:${r.version}`);
const approvals = (api: Api) => api.requests.filter((r) => r.fn === 'draft_approve')
  .map((r) => `${String(r.args.id)}:${String(r.args.version)}`);
const statuses = (db: string, ids: string[]) => psql(db, `SELECT string_agg(status::text || ':' || version, ','
  ORDER BY array_position('{${ids.join(',')}}'::uuid[], id)) FROM core.draft_entry WHERE id = ANY('{${ids.join(',')}}'::uuid[]);`);
/** P9.6: whether the card flips and its node snaps. */
const moved = (page: Page) => drafts(page).evaluate((el) =>
  [el.classList.contains('flip'), el.querySelector('.tcard-node')?.classList.contains('snapq') ?? false]);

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
  test.setTimeout(90_000);
  await test.step('all accepted: one approval per row of the board, its id and version, in its order; the card in sync', async () => {
    const db = freshCopy('sync_june_0', 'c8_2_ok');
    const api = await openHome(page, db);
    const shown = boardRows(api);
    expect(shown).toHaveLength(2);
    await page.getByRole('button', { name: 'Validate 2', exact: true }).click();
    await expect(drafts(page)).toContainText('Done');
    expect(approvals(api)).toEqual(shown);
    expect(submitted(db)).toEqual([]);
    expect(boardRows(api)).toEqual([]);
    await expect(page.getByRole('alert')).toHaveCount(0);
  });

  await test.step('the second row withdrawn after the board was read: the first posted, the second refused as the database says it; the books are in sync then (nothing left to validate), but the refused action plays no moment', async () => {
    const db = freshCopy('sync_june_0', 'c8_2_refused');
    const api = await openHome(page, db);
    const shown = boardRows(api);
    const ids = shown.map((x) => x.split(':')[0] ?? '');
    const r = callAs(db, AYA, 'core', 'draft_withdraw', { id: ids[1] });
    expect(r.status, r.body).toBe(200);
    await page.getByRole('button', { name: 'Validate 2', exact: true }).click();
    await expect(page.getByRole('alert')).toHaveText(`${ECR_10}SYNC-ECR-10`);
    await expect(drafts(page)).toContainText('Done');
    expect(approvals(api)).toEqual(shown);
    expect(await moved(page)).toEqual([false, false]);
    expect(statuses(db, ids)).toBe(`posted:${shown[0]?.split(':')[1]},draft:${shown[1]?.split(':')[1]}`);
  });

  await test.step('the first row withdrawn: one approval, nothing more; the second stays submitted and the board is read again', async () => {
    const db = freshCopy('sync_june_0', 'c8_2_first');
    const api = await openHome(page, db);
    const shown = boardRows(api);
    const ids = shown.map((x) => x.split(':')[0] ?? '');
    const r = callAs(db, AYA, 'core', 'draft_withdraw', { id: ids[0] });
    expect(r.status, r.body).toBe(200);
    await page.getByRole('button', { name: 'Validate 2', exact: true }).click();
    await expect(page.getByRole('alert')).toHaveText(`${ECR_10}SYNC-ECR-10`);
    await expect(page.getByRole('button', { name: 'Validate 1', exact: true })).toBeEnabled();
    expect(approvals(api)).toEqual(shown.slice(0, 1));
    expect(boardRows(api)).toEqual(shown.slice(1));
    expect(await moved(page)).toEqual([false, false]);
    expect(statuses(db, ids)).toBe(`draft:${shown[0]?.split(':')[1]},submitted:${shown[1]?.split(':')[1]}`);
  });

  await test.step('the second row edited and submitted again: Home sends the version it showed, the database refuses it', async () => {
    const db = freshCopy('sync_june_0', 'c8_2_edited');
    const api = await openHome(page, db);
    const shown = boardRows(api);
    const ids = shown.map((x) => x.split(':')[0] ?? '');
    const seen = Number(shown[1]?.split(':')[1]);
    expect(callAs(db, AYA, 'core', 'draft_withdraw', { id: ids[1] }).status).toBe(200);
    psql(db, `UPDATE core.draft_line SET debit = debit * 2, credit = credit * 2 WHERE draft_id = '${ids[1]}';`);
    expect(callAs(db, AYA, 'core', 'draft_submit', { id: ids[1] }).status).toBe(200);
    await page.getByRole('button', { name: 'Validate 2', exact: true }).click();
    await expect(page.getByRole('alert')).toHaveText(`${ECR_09}SYNC-ECR-09`);
    // the refusal shows at once; the board read again shows the edited draft, with its new version
    await expect(page.getByRole('button', { name: 'Validate 1', exact: true })).toBeEnabled();
    expect(approvals(api)).toEqual(shown);
    expect(boardRows(api)).toEqual([`${ids[1]}:${seen + 1}`]);
    expect(statuses(db, ids)).toBe(`posted:${shown[0]?.split(':')[1]},submitted:${seen + 1}`);
    expect(await moved(page)).toEqual([false, false]);
  });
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
