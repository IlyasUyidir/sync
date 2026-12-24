// F3.7, F3.23, F3.24: the draft editor against the real database functions, on fresh copies of the june checkpoint.
import { expect, test, type Page } from '@playwright/test';
import { callAs, freshCopy, psql, serveBooks, type Api } from './support/books';

const AYA = ['aya@sync-demo.ma', 'Aya-demo-2025'] as const;
const ILYAS = ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'] as const;

async function openJournal(page: Page, db: string, who: readonly [string, string] = AYA): Promise<Api> {
  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  const api = await serveBooks(page, db, ...who);
  await page.goto('/journal');
  await expect(page.getByText('Week of')).toBeVisible();
  return api;
}

const check = (page: Page) => page.getByRole('complementary', { name: 'Draft check' });
const panel = (page: Page) => page.getByRole('complementary', { name: 'Selected entry' });
const button = (page: Page, name: string) => page.getByRole('button', { name, exact: true });
const line = (page: Page, what: string, n: number) => page.getByLabel(`${what}, line ${n}`, { exact: true });
/** Types in a field that chooses from a list, and takes its first choice. */
async function choose(page: Page, field: ReturnType<Page['getByLabel']>, text: string) {
  await field.fill(text);
  await page.keyboard.press('Enter');
}
const lines = (db: string, id: string) => psql(db, `SELECT string_agg(concat_ws(' ', l.account_no, p.name, l.tax_code, l.debit, l.credit), ' | ' ORDER BY l.line_no)
  FROM core.draft_line l LEFT JOIN core.party p ON p.id = l.party_id WHERE l.draft_id = '${id}'`);
const draft = (db: string, piece: string) => psql(db, `SELECT id FROM core.draft_entry WHERE piece_ref = '${piece}' AND status <> 'discarded'`);
const state = (db: string, id: string) => psql(db, `SELECT concat_ws(' ', status, version) FROM core.draft_entry WHERE id = '${id}'`).replace(/ \d+$/, '');
const PDF = { name: 'reçu juin.pdf', mimeType: 'application/pdf', buffer: Buffer.from('%PDF-1.4 editor') };

test('F3-21 a draft written by hand: checked as it is typed, saved, its receipt attached, submitted, taken back, discarded', async ({ page }) => {
  test.setTimeout(90_000);
  const db = freshCopy('sync_june_0', 'f3_21');
  const api = await openJournal(page, db);
  const audits = () => Number(psql(db, "SELECT count(*) FROM core.audit_log WHERE category = 'draft'"));
  await button(page, 'New draft').click();
  await page.getByLabel('Label', { exact: true }).fill('Paper');
  await choose(page, line(page, 'Account', 1), '6125');
  await choose(page, line(page, 'TVA code', 1), 'T20');
  await line(page, 'Debit', 1).fill('100,5');
  await choose(page, line(page, 'Account', 2), '4411');
  await choose(page, line(page, 'Party', 2), 'impr');
  await line(page, 'Credit', 2).fill('120');

  await test.step('what the database says of it, and nothing written yet', async () => {
    await expect(check(page).getByRole('list', { name: 'To fix' })).toContainText('Debit and credit differ by 19,50');
    await expect(check(page).getByRole('heading')).toHaveText('2 things to fix');
    await expect(page.locator('.ed tfoot')).toHaveText('Difference −19,50100,50120,00');
    await expect(line(page, 'Debit', 1)).toHaveValue('100,50');
    expect(api.calls.filter((c) => c === 'draft_check').length).toBeLessThan(14);
    expect([api.calls.includes('draft_save'), psql(db, "SELECT count(*) FROM core.draft_entry WHERE label = 'Paper'")]).toEqual([false, '0']);
  });

  await test.step('unbalanced, it is saved all the same; saved again as it is, nothing is sent', async () => {
    const before = audits();
    await page.getByLabel('Piece reference').fill('PA-1');
    await button(page, 'Save').click();
    await expect(button(page, 'Save')).toBeDisabled();
    await expect.poll(() => lines(db, draft(db, 'PA-1'))).toBe('6125 T20 100.50 0.00 | 4411 Imprimerie Nour 0.00 120.00');
    expect(audits()).toBe(before + 1);
    await expect(page.locator('.header-headline')).toHaveText('18 rows, 4 drafts');
  });
  const id = draft(db, 'PA-1');

  await test.step('a refused submit says why and leaves the draft on the desk', async () => {
    await button(page, 'Submit').click();
    await expect(page.getByRole('alert')).toContainText('SYNC-ECR-01');
    expect(state(db, id)).toBe('draft');
    await expect(line(page, 'Credit', 2)).toHaveValue('120,00');
  });

  await test.step('mended, with its receipt: saved and submitted in one go, and the panel follows it', async () => {
    await page.locator('.ed-drop input').setInputFiles({ name: 'a.pdf', mimeType: 'application/pdf', buffer: Buffer.from('not a pdf') });
    await expect(check(page).getByRole('alert')).toContainText('SYNC-DOC-01');
    await page.locator('.ed-drop input').setInputFiles({ ...PDF, buffer: Buffer.alloc(5_242_881, '%PDF-') });
    await expect(check(page).getByRole('alert')).toHaveText('Files up to 5 MBSYNC-DOC-02');
    await page.locator('.ed-drop input').setInputFiles(PDF);
    await expect(check(page).locator('.ed-doc')).toHaveText('reçu juin.pdf');
    await expect(check(page).getByRole('alert')).toHaveCount(0);
    await choose(page, line(page, 'Account', 3), '34552');
    await choose(page, line(page, 'TVA code', 3), 'T20');
    await line(page, 'Debit', 3).fill('19,5');
    await expect(check(page).getByRole('heading')).toHaveText('Ready to submit');
    const from = api.calls.length;
    await button(page, 'Submit').click();
    await expect(panel(page).locator('.sel-meta')).toContainText('Aya → Ilyas waiting');
    expect(api.calls.slice(from).filter((c) => c.startsWith('draft_') && c !== 'draft_check' && c !== 'draft_form')).toEqual(['draft_save', 'draft_finish']);
    await expect(panel(page)).toContainText('reçu juin.pdf');
    expect(state(db, id)).toBe('submitted');
    await expect(button(page, 'Edit')).toHaveCount(0);
  });

  await test.step('taken back, opened again as it was, then discarded with its reason', async () => {
    await button(page, 'Withdraw').click();
    await button(page, 'Edit').click();
    await expect(line(page, 'Account', 3)).toHaveValue(/^34552 /);
    await expect(line(page, 'Party', 2)).toHaveValue('Imprimerie Nour');
    await expect(check(page).locator('.ed-doc')).toHaveText('reçu juin.pdf');
    await expect(button(page, 'Save')).toBeDisabled();
    await button(page, 'Discard').click();
    await check(page).getByLabel('Why discard it (optional)').fill('Typed twice');
    await button(page, 'Discard').click();
    await expect(page.getByText('Week of')).toBeVisible();
    expect(state(db, id)).toBe('discarded');
    expect(psql(db, "SELECT reason FROM core.audit_log WHERE action = 'draft_discard' ORDER BY id DESC LIMIT 1")).toBe('Typed twice');
    await expect(page.locator('.header-headline')).toHaveText('17 rows, 3 drafts');
  });
});

test('F3-22 the drafts of other months stand beside the month: their maker edits one, a finance manager validates one', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f3_22');
  const make = (label: string, date: string) => {
    const r = callAs(db, AYA, 'core', 'draft_save', { draft: { journal: 'OD', date, label, piece_ref: label, document_id: null,
      lines: [{ account_no: '6133', debit: '1200' }, { account_no: '5141', credit: '1200' }] } });
    expect(r.status, r.body).toBe(200);
    return (JSON.parse(r.body) as { id: string }).id;
  };
  const may = make('MAY-1', '2025-05-30');
  const july = make('JUL-1', '2025-07-01');
  expect(callAs(db, AYA, 'core', 'draft_submit', { id: may }).status).toBe(200);

  await openJournal(page, db);
  await expect(page.locator('.header-headline')).toHaveText('17 rows, 3 drafts');
  await page.getByTitle('July 2025, 1 draft').click();
  await expect(panel(page).locator('.sel-meta')).toContainText('waits for 1 July');
  await button(page, 'Edit').click();
  await expect(check(page).getByRole('list', { name: 'To fix' })).toHaveText('Date is after todaySYNC-ECR-08');
  await page.getByLabel('Date', { exact: true }).fill('29/06/2025');
  await expect(check(page).getByRole('heading')).toHaveText('Ready to submit');
  await button(page, 'Submit').click();
  await expect(page.getByTitle('July 2025, 1 draft')).toHaveCount(0);
  await expect(page.locator('.strip-day[aria-pressed="true"] .strip-d')).toHaveText('29');
  expect(state(db, july)).toBe('submitted');

  await openJournal(page, db, ILYAS);
  await page.getByTitle('May 2025, 1 draft').click();
  await panel(page).getByRole('button', { name: 'Validate', exact: true }).click();
  await expect(page.getByTitle('May 2025, 1 draft')).toHaveCount(0);
  await expect(page.getByRole('alert')).toHaveCount(0);
  expect(psql(db, `SELECT entry_date FROM core.entry WHERE draft_id = '${may}'`)).toBe('2025-05-30');
});

test('F3-23 a template shows its lines before anything is written, then makes the draft the editor opens', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f3_23');
  const api = await openJournal(page, db);
  await button(page, 'New draft').click();
  await page.getByLabel('Label', { exact: true }).fill('Printing');
  await button(page, 'From a template').click();
  const preview = page.getByRole('complementary', { name: 'Preview' });
  await expect(page.getByLabel('Label', { exact: true })).toHaveValue('Printing');
  await expect(button(page, 'Make the draft')).toBeDisabled();
  await choose(page, page.getByLabel('Supplier', { exact: true }), 'imprimerie');
  await page.getByLabel('Piece reference').fill('IN-9');
  await choose(page, page.getByLabel('Expense account'), '6125');
  await page.getByLabel('Before TVA').fill('1420');
  await expect(preview.locator('.line-total')).toHaveText('1 704,001 704,00');
  await button(page, 'Another amount').click();
  const second = page.getByRole('group', { name: 'Amount 2', exact: true });
  await choose(page, second.getByLabel('Expense account'), '6111');
  await choose(page, second.getByLabel('TVA code'), 'T10');
  await second.getByLabel('Before TVA').fill('10');
  await expect(preview.locator('.line-total')).toHaveText('1 715,001 715,00');
  expect([api.calls.includes('draft_from_template'), draft(db, 'IN-9')]).toEqual([false, '']);
  // another template of a supplier keeps the supplier; one of a customer does not
  // what it has no place for is left once its maker says so: the second amount, the accounts, then the supplier
  await page.getByRole('button', { name: /^Supplier payment by bank/ }).click();
  await button(page, 'Keep editing').click();
  await expect(second.getByLabel('Before TVA')).toHaveValue('10,00');
  await page.getByRole('button', { name: /^Supplier payment by bank/ }).click();
  await button(page, 'Leave it').click();
  await expect(page.getByLabel('Supplier', { exact: true })).toHaveValue('Imprimerie Nour');
  await expect(page.getByLabel('Amount', { exact: true })).toHaveValue('1 420,00');
  await page.getByRole('button', { name: /^Customer advance/ }).click();
  await button(page, 'Leave it').click();
  await expect(page.getByLabel('Customer', { exact: true })).toHaveValue('');
  await choose(page, page.getByLabel('Customer', { exact: true }), 'acme');
  await page.getByLabel('Amount', { exact: true }).fill('1 200,00');
  await expect(preview.locator('.line-total')).toHaveText('1 200,001 200,00');
  await button(page, 'Make the draft').click();
  await expect(check(page).getByRole('heading')).toHaveText('Ready to submit');
  const id = draft(db, 'IN-9');
  expect(lines(db, id)).toBe('5141 1200.00 0.00 | 4421 Acme SARL T20 0.00 1200.00');
  // still an advance (F4.37): its template goes with it, so it is not turned into a sale
  await choose(page, line(page, 'Account', 2), '7111');
  await expect(button(page, 'Submit')).toBeEnabled();
  await expect(check(page).getByRole('list', { name: 'To fix' })).toContainText('An advance is money received by the bank or the cash, whole on account 4421 (SYNC-INV-25)');
  await button(page, 'June').click();
  await button(page, 'Leave it').click();
  await expect(panel(page)).toContainText('IN-9');
});

test('F3-24 what is typed is never lost unsaid: on another page, on a change made elsewhere, on a draft sent back', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f3_24');
  await openJournal(page, db);
  const printing = psql(db, "SELECT id FROM core.draft_entry WHERE label = 'Printing'");
  await button(page, 'T 26').click();
  await button(page, 'Edit').click();
  await page.getByLabel('Piece reference').fill('PR-1');

  await test.step('another page, then back: the draft as it was typed', async () => {
    await page.getByRole('link', { name: 'Inbox' }).click();
    await page.getByRole('link', { name: 'Journal' }).click();
    await expect(page.getByLabel('Piece reference')).toHaveValue('PR-1');
  });

  await test.step('changed in another session: it says so, saves nothing over it, and reloads when asked', async () => {
    const version = psql(db, `SELECT version FROM core.draft_entry WHERE id = '${printing}'`);
    const open = JSON.parse(callAs(db, AYA, 'core', 'draft_open', { id: printing }).body) as { lines: Record<string, unknown>[] };
    const same = open.lines.map(({ account_no, party_id, label, tax_code, debit, credit }) => ({ account_no, party_id, label, tax_code, debit, credit }));
    expect(callAs(db, AYA, 'core', 'draft_save', { draft: { journal: 'ACH', date: '2025-06-26', label: 'Printing, June', piece_ref: null, document_id: null, lines: same }, id: printing, version }).status).toBe(200);
    await button(page, 'Save').click();
    await expect(page.locator('.shell-page > .refusal')).toContainText('SYNC-ECR-09');
    expect(psql(db, `SELECT concat_ws(' ', label, piece_ref) FROM core.draft_entry WHERE id = '${printing}'`)).toBe('Printing, June');
    await expect(page.getByLabel('Piece reference')).toHaveValue('PR-1');
    await button(page, 'Reload it, without what you typed').click();
    await expect(page.getByLabel('Label', { exact: true })).toHaveValue('Printing, June');
    await expect(page.getByLabel('Piece reference')).toHaveValue('');
  });

  await test.step('sent back: the editor shows the reason; mended, it goes again', async () => {
    await page.getByLabel('Piece reference').fill('PR-2');
    await button(page, 'Submit').click();
    await expect(button(page, 'Withdraw')).toBeVisible();
    const version = psql(db, `SELECT version FROM core.draft_entry WHERE id = '${printing}'`);
    expect(callAs(db, ILYAS, 'core', 'draft_reject', { id: printing, version, reason: 'The paper says PR-3' }).status).toBeLessThan(300);
    await page.reload();
    await button(page, 'T 26').click();
    await button(page, 'Edit').click();
    await expect(check(page).locator('.sent-back')).toHaveText('Sent backThe paper says PR-3');
    await page.getByLabel('Piece reference').fill('PR-3');
    await button(page, 'Submit').click();
    await expect(button(page, 'Withdraw')).toBeVisible();
    expect([state(db, printing), psql(db, `SELECT piece_ref FROM core.draft_entry WHERE id = '${printing}'`)]).toEqual(['submitted', 'PR-3']);
  });
});

/** Holds the next answer of a function, until the function it gives is called. */
async function hold(page: Page, fn: string): Promise<() => void> {
  let free: () => void = () => undefined;
  const held = new Promise<void>((r) => { free = r; });
  await page.route(`**/api/rpc/${fn}`, async (route) => { await held; await route.fallback(); }, { times: 1 });
  return free;
}

test('F3-26 a template and what was typed before it: nothing goes unsaid, and its draft is made once', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f3_26');
  await openJournal(page, db);
  const asked = page.getByRole('alertdialog', { name: 'Not saved' });
  await button(page, 'New draft').click();
  await choose(page, line(page, 'Account', 1), '6111');
  await line(page, 'Debit', 1).fill('777');
  await button(page, 'From a template').click();
  await choose(page, page.getByLabel('Supplier', { exact: true }), 'imprimerie');
  await page.getByLabel('Piece reference').fill('IN-7');
  await choose(page, page.getByLabel('Expense account'), '6125');
  await page.getByLabel('Before TVA').fill('1420');

  await test.step('another template keeps the amount and an account it takes', async () => {
    await page.getByRole('button', { name: /^Purchase paid in cash/ }).click();
    await expect(page.getByLabel('Before TVA')).toHaveValue('1 420,00');
    await expect(page.getByLabel('Expense account')).toHaveValue(/^6125 /);
  });

  await test.step('back to the blank draft: it asks first, and keeps the header', async () => {
    await button(page, 'Blank draft').click();
    await expect(asked).toBeVisible();
    await button(page, 'Keep editing').click();
    await expect(page.getByLabel('Before TVA')).toHaveValue('1 420,00');
    await button(page, 'Blank draft').click();
    await button(page, 'Leave it').click();
    await expect(page.getByLabel('Piece reference')).toHaveValue('IN-7');
    await expect(line(page, 'Debit', 1)).toHaveValue('777,00');
  });

  await test.step('made: the lines typed by hand are left only once their maker says so; not opened, it is not made again', async () => {
    await button(page, 'From a template').click();
    await choose(page, page.getByLabel('Supplier', { exact: true }), 'imprimerie');
    await choose(page, page.getByLabel('Expense account'), '6125');
    await page.getByLabel('Before TVA').fill('1420');
    await button(page, 'Make the draft').click();
    await expect(asked).toBeVisible();
    expect(draft(db, 'IN-7')).toBe('');
    await page.route('**/api/rpc/draft_open', (r) => r.abort(), { times: 1 });
    await button(page, 'Leave it').click();
    await expect(page.locator('.shell-page > .refusal')).toHaveText('No answer from the server');
    await expect(panel(page)).toContainText('IN-7');
    await expect(button(page, 'Make the draft')).toHaveCount(0);
    expect(draft(db, 'IN-7')).toMatch(/^[0-9a-f-]{36}$/);
    await button(page, 'Edit').click();
    await expect(page.getByLabel('Piece reference')).toHaveValue('IN-7');
  });
});

test('F3-27 submitted or discarded as the desk shows it: not what another session saved, nor without what was typed meanwhile', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f3_27');
  const printing = psql(db, "SELECT id FROM core.draft_entry WHERE label = 'Printing'");
  psql(db, `UPDATE core.draft_entry SET piece_ref = 'PR-9' WHERE id = '${printing}'`);
  await openJournal(page, db);
  await button(page, 'T 26').click();
  await button(page, 'Edit').click();
  await expect(check(page).getByRole('heading')).toHaveText('Ready to submit');
  psql(db, `UPDATE core.draft_entry SET label = 'Printing, twice' WHERE id = '${printing}'`);
  await button(page, 'Submit').click();
  await expect(page.locator('.shell-page > .refusal')).toContainText('SYNC-ECR-09');
  // nor is it discarded
  await button(page, 'Discard').click();
  const refused = page.waitForResponse('**/api/rpc/draft_finish');
  await button(page, 'Discard').click();
  expect((await refused).status()).toBe(409);
  await expect(page.locator('.shell-page > .refusal')).toContainText('SYNC-ECR-09');
  expect(state(db, printing)).toBe('draft');
  await button(page, 'Reload it, without what you typed').click();
  await expect(page.getByLabel('Label', { exact: true })).toHaveValue('Printing, twice');

  const free = await hold(page, 'draft_finish');
  const sent = page.waitForRequest('**/api/rpc/draft_finish');
  await button(page, 'Submit').click();
  await sent;
  await page.getByLabel('Label', { exact: true }).pressSequentially(' more');
  await expect(page.getByLabel('Label', { exact: true })).toHaveValue('Printing, twice');
  free();
  await expect(button(page, 'Withdraw')).toBeVisible();
  expect([state(db, printing), psql(db, `SELECT label FROM core.draft_entry WHERE id = '${printing}'`)]).toEqual(['submitted', 'Printing, twice']);
});
