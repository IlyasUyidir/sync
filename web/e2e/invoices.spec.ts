// F4.72 to F4.75: the Invoices screen against the real database functions, on fresh copies of the june checkpoint.
import { expect, test, type Page } from '@playwright/test';
import { callAs, freshCopy, psql, serveBooks, type Api } from './support/books';

const ILYAS = ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'] as const;
const AYA = ['aya@sync-demo.ma', 'Aya-demo-2025'] as const;
const OMAR = ['omar@sync-demo.ma', 'Omar-demo-2025'] as const;

async function open(page: Page, db: string, who: readonly [string, string]): Promise<Api> {
  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  const api = await serveBooks(page, db, ...who);
  await page.goto('/invoices');
  await expect(page.getByRole('region', { name: 'Aged balance' })).toBeVisible();
  return api;
}
const button = (page: Page, name: string | RegExp) => page.getByRole('button', { name, exact: true });
const lane = (page: Page, name: string) => page.locator('.iv-lane').filter({ hasText: name });
const bar = (page: Page, number: string) => page.locator('.iv-bar').filter({ hasText: number });
const wait = (page: Page) => page.getByRole('region', { name: 'Payment to match' });
const party = (db: string, name: string) => psql(db, `SELECT id FROM core.party WHERE name = '${name}'`);

/** Money booked by Aya and validated by Ilyas, matched to nothing; its entry. */
function booked(db: string, template: string, name: string, amount: string, piece: string): string {
  const made = callAs(db, AYA, 'core', 'draft_from_template', { code: template,
    params: { date: '2025-06-27', party_id: party(db, name), piece_ref: piece, amount: Number(amount) } });
  expect(made.status, made.body).toBe(200);
  const id = JSON.parse(made.body) as string;
  expect(callAs(db, AYA, 'core', 'draft_submit', { id }).status).toBe(200);
  const version = Number(psql(db, `SELECT version FROM core.draft_entry WHERE id = '${id}'`));
  expect(callAs(db, ILYAS, 'core', 'draft_approve', { id, version }).status).toBe(200);
  return psql(db, `SELECT id FROM core.entry WHERE draft_id = '${id}'`);
}

test('F4-68 both sides of June, each customer reminded once a day, a refusal shown and the books read again', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f4_68');
  const api = await open(page, db, ILYAS);
  await expect(page.locator('.iv-name')).toHaveText(['Acme SARL', 'Atlas Trading', 'Hôtel Medina', 'Sahara Foods']);
  await expect(bar(page, 'FAC-2025-0009')).toHaveAttribute('title', 'FAC-2025-0009, 4 800,00, due 24/06/2025');
  await expect(bar(page, 'FAC-2025-0009')).toContainText('2 400,00 left');
  await expect(lane(page, 'Sahara Foods')).toContainText('25 680,00 not due yet');
  await expect(button(page, /^Remind /)).toHaveCount(3);
  await expect(wait(page)).toHaveCount(0);

  // both sides are read before the screen shows: no call when one is picked
  const read = api.calls.length;
  await page.getByRole('tab', { name: 'Suppliers', exact: true }).click();
  await expect(page.locator('.iv-name')).toHaveText(['Al Baraka Market', 'Atlas Logistique', 'Imprimerie Nour']);
  await expect(lane(page, 'Al Baraka Market')).toContainText('All paid');
  await expect(button(page, /^Remind /)).toHaveCount(0);
  await page.getByRole('tab', { name: 'Customers', exact: true }).click();
  expect(api.calls).toHaveLength(read);

  await button(page, 'Remind Acme SARL').click();
  await expect(lane(page, 'Acme SARL')).toContainText('Reminded today');
  await expect(button(page, /^Remind /)).toHaveCount(2);
  expect(api.requests.filter((r) => r.fn === 'remind').map((r) => r.args)).toEqual([{ party_id: party(db, 'Acme SARL') }]);

  // Aya reminds Medina first
  expect(callAs(db, AYA, 'inv', 'remind', { party_id: party(db, 'Hôtel Medina') }).status).toBe(200);
  await button(page, 'Remind Hôtel Medina').click();
  await expect(page.getByRole('alert')).toContainText('SYNC-INV-24');
  await expect(lane(page, 'Hôtel Medina')).toContainText('Reminded today');
  await expect(page.locator('.iv-ping')).toHaveCount(0);
});

test('F4-69 a payment that waits is matched by the accountant with the letter told, then seen in the Journal', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f4_69');
  const entry = booked(db, 'CUST_PAY', 'Hôtel Medina', '4200.00', 'VIR-M');
  await test.step('the finance manager and the auditor see it, without Match; the auditor without Remind', async () => {
    await open(page, db, ILYAS);
    await expect(wait(page)).toContainText('4 200,00 = 4 200,00');
    await expect(button(page, /^Match/)).toHaveCount(0);
    // on a phone the timeline slides in its card, the page does not
    await page.setViewportSize({ width: 390, height: 900 });
    await expect.poll(() => page.evaluate(() => document.documentElement.scrollWidth)).toBe(390);
    await page.setViewportSize({ width: 1440, height: 900 });
    await open(page, db, OMAR);
    await expect(wait(page)).toBeVisible();
    await expect(button(page, /^(Match|Remind)/)).toHaveCount(0);
  });
  await test.step('matched', async () => {
    const api = await open(page, db, AYA);
    await expect(page.getByRole('region', { name: 'Aged balance' })).toContainText('4 200,00 not applied yet');
    await expect(bar(page, 'FAC-2025-0010').locator('.asks')).toHaveText('?');
    const name = await button(page, /^Match, letter /).textContent();
    const letter = (name ?? '').split(' ').at(-1) ?? '';
    await button(page, name ?? '').click();
    await expect(page.locator('.iv-done')).toContainText(`${letter}FAC-2025-0010 settled by BQ-`);
    await expect(wait(page)).toHaveCount(0);
    await expect(bar(page, 'FAC-2025-0010')).toContainText('paid');
    await expect(bar(page, 'FAC-2025-0010').locator('.iv-dot')).toHaveText([letter]);
    await expect(page.getByRole('region', { name: 'Aged balance' })).not.toContainText('not applied yet');
    expect(api.calls.filter((c) => c === 'allocate')).toHaveLength(1);
    await page.getByRole('link', { name: 'See it in Journal', exact: true }).click();
    await expect(page.getByRole('complementary', { name: 'Selected entry' })).toContainText(psql(db, `SELECT ref FROM core.entry WHERE id = ${entry}`));
  });
  await test.step('a supplier\'s, matched by a colleague meanwhile: refused, and gone', async () => {
    booked(db, 'SUPP_PAY', 'Atlas Logistique', '2520.00', 'VIR-L');
    const api = await open(page, db, AYA);
    await page.getByRole('tab', { name: 'Suppliers', exact: true }).click();
    await expect(wait(page)).toContainText('−2 520,00');
    const side = JSON.parse(api.requests.filter((r) => r.fn === 'screen').at(-1)?.body ?? '{}') as { waiting: Record<string, unknown> };
    expect(callAs(db, AYA, 'inv', 'allocate', { debit_line_id: side.waiting.debit_line_id, credit_line_id: side.waiting.credit_line_id, amount: 2520 }).status).toBe(200);
    await button(page, /^Match, letter /).click();
    await expect(page.getByRole('alert')).toContainText('SYNC-INV-09');
    await expect(wait(page)).toHaveCount(0);
    await expect(bar(page, 'AL-851')).toContainText('paid');
    await expect(page.locator('.iv-done')).toHaveCount(0);
  });
});

test('F4-70 a page of fifty customers and the next; with none, the screen says so', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f4_70');
  // 60 customers with one invoice each, written past the ledger's rules: the screen only reads them
  psql(db, `SET session_replication_role = replica;
    CREATE TEMP TABLE c AS SELECT n, gen_random_uuid() AS party, gen_random_uuid() AS draft FROM generate_series(1, 60) n;
    INSERT INTO core.party (id, kind, name, is_professional) SELECT party, 'customer', 'Zone ' || lpad(n::text, 2, '0'), false FROM c;
    INSERT INTO inv.invoice (kind, party_id, invoice_date, due_date, posting_date, draft_id) SELECT 'sale', party, '2025-06-10', '2025-07-10', '2025-06-10', draft FROM c;
    INSERT INTO core.entry (fiscal_year_id, journal_code, number, entry_date, label, piece_ref, draft_id, created_by, validated_by, validated_at)
      SELECT e.fiscal_year_id, 'VTE', 1000 + n, '2025-06-10', 'Sale', 'Z-' || n, draft, e.created_by, e.validated_by, e.validated_at
        FROM c CROSS JOIN (SELECT * FROM core.entry WHERE journal_code = 'VTE' ORDER BY id LIMIT 1) e;
    INSERT INTO core.entry_line (entry_id, line_no, account_no, party_id, debit, credit)
      SELECT e.id, k, CASE k WHEN 1 THEN '3421' ELSE '7111' END, CASE k WHEN 1 THEN c.party END, CASE k WHEN 1 THEN 100 ELSE 0 END, CASE k WHEN 2 THEN 100 ELSE 0 END
        FROM c JOIN core.entry e ON e.draft_id = c.draft CROSS JOIN generate_series(1, 2) k;`);
  await open(page, db, ILYAS);
  await expect(page.locator('.iv-lane')).toHaveCount(50);
  const head = await page.locator('header').first().textContent();
  await button(page, 'Next 50').click();
  await expect(page.locator('.iv-lane')).toHaveCount(14);
  await expect(page.locator('.iv-name').last()).toHaveText('Zone 60');
  await expect(button(page, 'Next 50')).toHaveCount(0);
  expect(await page.locator('header').first().textContent()).toBe(head);
  await button(page, 'First page').click();
  await expect(page.locator('.iv-name').first()).toHaveText('Acme SARL');

  psql(db, "SET session_replication_role = replica; DELETE FROM inv.invoice WHERE kind = 'sale'");
  await open(page, db, ILYAS);
  await expect(page.getByText('No customer owes you anything this month', { exact: true })).toBeVisible();
  await expect(page.locator('.iv-lane')).toHaveCount(0);
});

// ---- one invoice: written, sent back, opened (F4.76 to F4.80)
const field = (page: Page, name: string) => page.getByLabel(name, { exact: true });
const go = (page: Page) => page.getByRole('button', { name: 'All invoices', exact: true }).click();
const status = (db: string, piece: string) => psql(db, `SELECT status FROM core.draft_entry WHERE piece_ref = '${piece}'`);
const sums = (page: Page) => page.getByRole('group', { name: 'Sums' });
async function choose(page: Page, name: string, text: string) {
  await field(page, name).fill(text);
  await page.keyboard.press('Enter');
}
async function line(page: Page, n: number, what: string, quantity: string, price: string) {
  await field(page, `What, line ${n}`).fill(what);
  await field(page, `Quantity, line ${n}`).fill(quantity);
  await field(page, `Price, line ${n}`).fill(price);
}
/** Ilyas sends Aya's June draft back. */
function sentBack(db: string): string {
  const [id = '', version = ''] = psql(db, "SELECT id || ' ' || version FROM core.draft_entry WHERE piece_ref = 'INV-000019'").split(' ');
  expect(callAs(db, ILYAS, 'core', 'draft_reject', { id, version: Number(version), reason: 'The price we agreed is 5 500,00' }).status).toBe(200);
  return psql(db, `SELECT id FROM inv.invoice WHERE draft_id = '${id}'`);
}

test('F4-75 a sale written on the invoice itself: told as it is typed, kept, made, dashed on the timeline, submitted', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f4_75');
  const api = await open(page, db, AYA);
  const header = await page.locator('.pair').textContent();
  await button(page, 'New invoice').click();
  await expect(page.getByText('Who is it for?', { exact: true })).toBeVisible();
  await expect(button(page, 'Make the draft')).toBeDisabled();
  await field(page, 'Customer').click();
  await expect(page.getByRole('option', { name: /^Acme SARL/ })).toHaveText('Acme SARL4 800,00 late, 41 days');
  await choose(page, 'Customer', '0042298');
  await expect(field(page, 'Customer')).toHaveValue('Hôtel Medina');
  await line(page, 1, 'Meeting chairs', '12', '450');
  await line(page, 2, 'Side tables', '4', '300');
  await field(page, 'Discount, line 2').fill('10');
  await expect(sums(page)).toHaveText('Before TVA6 480,00TVA 20 %1 296,00Total7 776,00');
  await expect(field(page, 'Due')).toHaveValue('28/08/2025');
  await expect(page.getByRole('group', { name: 'Lines of its entry' })).toContainText('34217 776,00');
  await expect(page.getByText('Same total', { exact: true })).toBeVisible();
  // a line that cannot be read yet: the others still add up, and nothing can be made
  await field(page, 'What, line 3').fill('Delivery');
  await expect(page.getByText('Still to type', { exact: true })).toBeVisible();
  await expect(button(page, 'Make the draft')).toBeDisabled();
  await expect(sums(page)).toContainText('7 776,00');
  expect(psql(db, "SELECT count(*) FROM core.draft_entry WHERE piece_ref = 'INV-000020'")).toBe('0');

  // kept while another page shows
  await page.getByRole('link', { name: 'Home', exact: true }).click();
  await expect(page.locator('.nv')).toHaveCount(0);
  await page.getByRole('link', { name: 'Invoices', exact: true }).click();
  await button(page, 'Go on with the new invoice').click();
  await expect(field(page, 'What, line 2')).toHaveValue('Side tables');
  await page.getByRole('row').filter({ has: field(page, 'What, line 3') }).hover();
  await button(page, 'Remove line 3').click();
  await button(page, 'Make the draft').click();
  await expect(button(page, 'Submit')).toBeEnabled();
  expect(api.calls.filter((c) => c === 'invoice_create')).toHaveLength(1);
  expect(psql(db, "SELECT string_agg(concat_ws(' ', l.account_no, l.tax_code, l.debit, l.credit), ' | ' ORDER BY l.line_no) FROM core.draft_line l JOIN core.draft_entry d ON d.id = l.draft_id WHERE d.piece_ref = 'INV-000020'"))
    .toBe('3421 7776.00 0.00 | 7111 T20 0.00 6480.00 | 4455 T20 0.00 1296.00');
  await go(page);
  await expect(bar(page, 'INV-000020')).toContainText('draft, 7 776,00');
  await expect(page.locator('.pair')).toHaveText(header ?? '');
  await expect(button(page, 'New invoice')).toBeVisible();
  await button(page, 'Open INV-000020').click();
  await button(page, 'Submit').click();
  await expect(page.getByText('Waits for a stamp', { exact: true })).toBeVisible();
  expect(status(db, 'INV-000020')).toBe('submitted');
  expect(api.calls.filter((c) => c === 'invoice_update')).toHaveLength(0);
  await button(page, 'Withdraw').click();
  await expect(button(page, 'Submit')).toBeEnabled();
  expect(status(db, 'INV-000020')).toBe('draft');
});

test('F4-76 a draft sent back is corrected and submitted in one go; saved elsewhere meanwhile, nothing is sent; discarded, it goes', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f4_76');
  const id = sentBack(db);
  const api = await open(page, db, AYA);
  await expect(bar(page, 'INV-000019')).toContainText('sent back, 6 360,00');
  await button(page, 'Open INV-000019').click();
  await expect(page.getByRole('note')).toHaveText('Sent back by IlyasThe price we agreed is 5 500,00');
  await expect(button(page, 'Save only')).toBeDisabled();

  await test.step('saved in another session while she types: refused, then shown as it is', async () => {
    await field(page, 'Price, line 1').fill('5400');
    await expect(sums(page)).toContainText('6 480,00');
    const now = JSON.parse(callAs(db, AYA, 'inv', 'invoice_open', { id }).body) as { party: { id: string }; draft: { version: number } };
    expect(callAs(db, AYA, 'inv', 'invoice_update', { id, draft_version: now.draft.version, invoice: { party_id: now.party.id, invoice_date: '2025-06-24',
      items: [{ description: 'Goods', quantity: 1, unit_price: 5450, tva_code: 'T20', account_no: '7111' }] } }).status).toBe(200);
    await button(page, 'Submit again').click();
    await expect(page.getByRole('alert')).toContainText('SYNC-ECR-09');
    expect(status(db, 'INV-000019')).not.toBe('submitted');
    await button(page, 'Show it as it is now').click();
    await expect(field(page, 'Price, line 1')).toHaveValue('5 450,00');
  });

  await test.step('corrected: one update, one submit', async () => {
    const before = api.calls.filter((c) => c === 'invoice_update').length;
    await field(page, 'Price, line 1').fill('5500');
    await expect(sums(page)).toContainText('6 600,00');
    await go(page);
    await expect(bar(page, 'INV-000019')).toContainText('not saved');
    await button(page, 'Open INV-000019').click();
    await expect(button(page, /^Submit/)).toBeEnabled();
    await button(page, /^Submit/).click();
    await expect(page.getByText('Waits for a stamp', { exact: true })).toBeVisible();
    expect(api.calls.filter((c) => c === 'invoice_update')).toHaveLength(before + 1);
    expect(psql(db, "SELECT d.status || ' ' || sum(l.debit) FROM core.draft_entry d JOIN core.draft_line l ON l.draft_id = d.id WHERE d.piece_ref = 'INV-000019' GROUP BY d.status")).toBe('submitted 6600.00');
  });

  await test.step('withdrawn, saved, discarded', async () => {
    await button(page, 'Withdraw').click();
    await field(page, 'What, line 1').fill('Olive oil');
    await button(page, 'Save only').click();
    await expect(button(page, 'Save only')).toBeDisabled();
    expect(psql(db, `SELECT description FROM inv.invoice_item WHERE invoice_id = '${id}'`)).toBe('Olive oil');
    await go(page);
    await expect(bar(page, 'INV-000019')).not.toContainText('not saved');
    await button(page, 'Open INV-000019').click();
    await button(page, 'Discard').click();
    await field(page, 'Why discard it (optional)').fill('Ordered twice');
    await page.getByRole('article', { name: 'Discard' }).getByRole('button', { name: 'Discard', exact: true }).click();
    await expect(page.locator('.iv-lane')).toHaveCount(4);
    await expect(bar(page, 'INV-000019')).toHaveCount(0);
    expect(status(db, 'INV-000019')).toBe('discarded');
  });
});

test('F4-77 a customer made while its invoice waits, one account per line, a date refused as it is typed; an invoice opened by the other readers', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f4_77');
  await open(page, db, AYA);
  await button(page, 'New invoice').click();
  await line(page, 1, 'Chairs', '', '100');
  await line(page, 2, 'Delivery', '', '50');
  await field(page, 'Customer').fill('Riad Zitoun');
  await page.getByRole('option', { name: 'New customer' }).click();
  await expect(field(page, 'Name')).toHaveValue('Riad Zitoun');
  await field(page, 'ICE').fill('000000000000485');
  await field(page, 'Address').fill('5, derb Zitoun');
  await field(page, 'City').fill('Marrakech');
  await button(page, 'Add customer').click();
  await expect(page.getByText('5, derb Zitoun, Marrakech', { exact: false })).toBeVisible();
  await expect(sums(page)).toContainText('180,00');
  await button(page, 'One account per line').click();
  await choose(page, 'Delivery', '7124');
  await expect(page.getByRole('group', { name: 'Lines of its entry' })).toContainText('7124');
  await field(page, 'Due').fill('31/12/2025');
  await expect(page.getByRole('alert')).toContainText('SYNC-INV-16');
  await expect(page.getByText('To fix', { exact: true })).toBeVisible();
  await field(page, 'Due').fill('');
  await field(page, 'Date').click();
  await expect(field(page, 'Due')).toHaveValue('28/08/2025');
  await page.setViewportSize({ width: 390, height: 900 });
  await expect.poll(() => page.evaluate(() => document.documentElement.scrollWidth)).toBe(390);
  await page.setViewportSize({ width: 1440, height: 900 });
  await button(page, 'Make the draft').click();
  await expect(button(page, 'Submit')).toBeEnabled();
  await go(page);
  await expect(lane(page, 'Riad Zitoun')).toContainText('Not in the books yet');

  await open(page, db, OMAR);
  await expect(button(page, 'New invoice')).toHaveCount(0);
  await button(page, 'Open FAC-2025-0009').click();
  await expect(page.getByRole('article', { name: 'What is left' })).toContainText('2 400,00');
  await expect(page.locator('.nv-dot')).toHaveText(['C']);
  await expect(button(page, 'Remind')).toHaveCount(0);

  await open(page, db, ILYAS);
  await button(page, 'Open FAC-2025-0006').click();
  await expect(page.locator('.nv-days')).toHaveText('41 days late');
  await button(page, 'Remind').click();
  await expect(page.getByText('Reminded today')).toBeVisible();
  await go(page);
  await button(page, 'Open INV-000019').click();
  await page.getByRole('link', { name: 'Open in Journal', exact: true }).click();
  await expect(page.getByRole('complementary', { name: 'Selected entry' })).toContainText('INV-000019');
});

// ---- a payment and a credit note, typed over the invoice (F4.81 to F4.86)
const table = (page: Page) => page.locator('.nv-t tbody tr');
const booked2 = (page: Page) => page.getByRole('group', { name: 'Lines of its entry' });
const lines = (db: string, where: string) => psql(db, `SELECT string_agg(concat_ws(' ', l.account_no, l.debit, l.credit), ' | ' ORDER BY l.line_no) FROM core.draft_line l JOIN core.draft_entry d ON d.id = l.draft_id WHERE ${where}`);
/** Ilyas validates the draft with this piece reference. */
function validated(db: string, piece: string): void {
  const [id = '', version = ''] = psql(db, `SELECT id || ' ' || version FROM core.draft_entry WHERE piece_ref = '${piece}' AND status = 'submitted'`).split(' ');
  expect(callAs(db, ILYAS, 'core', 'draft_approve', { id, version: Number(version) }).status).toBe(200);
}

test('F4-83 one transfer over two invoices: told as it is typed, kept, submitted in one go, then on its way on each', async ({ page }) => {
  test.setTimeout(90_000);
  const db = freshCopy('sync_june_0', 'f4_83');
  const api = await open(page, db, AYA);
  await button(page, 'Open FAC-2025-0010').click();
  await button(page, 'Record payment').click();
  // opened: this invoice in full, its proof still to type
  await expect(field(page, 'Received')).toHaveValue('4 200,00');
  await expect(page.getByText('Still to type', { exact: true })).toBeVisible();
  await expect(button(page, 'Submit')).toBeDisabled();
  await field(page, 'Received').fill('10000');
  await field(page, 'Transfer reference').fill('VIR 204518');
  await expect(field(page, 'Paid now, FAC-2025-0010')).toHaveValue('4 200,00');
  await expect(field(page, 'Paid now, FAC-2025-0014')).toHaveValue('5 800,00');
  await expect(table(page).nth(1)).toContainText('1 400,00');
  await expect(booked2(page)).toHaveText('Debit514110 000,00Banques (soldes débiteurs)Credit342110 000,00Clients');
  await expect(page.getByRole('article', { name: 'What it books' })).toContainText('Hôtel Medina still owes1 400,00');
  await expect(page.locator('.nv-dot.next')).toHaveText('C');
  await expect(page.getByText('Same total', { exact: true })).toBeVisible();
  // left out, its money is over
  await page.getByRole('checkbox', { name: /FAC-2025-0014/ }).uncheck();
  await expect(page.getByText('5 800,00 more', { exact: true })).toBeVisible();
  await expect(page.getByRole('article', { name: 'What it books' })).toContainText('5 800,00 stays on their account');
  await page.getByRole('checkbox', { name: /FAC-2025-0014/ }).check();
  await expect(field(page, 'Paid now, FAC-2025-0014')).toHaveValue('5 800,00');
  await field(page, 'Paid now, FAC-2025-0014').fill('9000');
  await expect(page.getByRole('listitem').filter({ hasText: 'SYNC-INV-09' })).toContainText('FAC-2025-0014: amount is more than what remains to match (7 200,00)');
  await expect(button(page, 'Submit')).toBeDisabled();
  await field(page, 'Paid now, FAC-2025-0014').fill('');
  await field(page, 'Date').click();
  await expect(field(page, 'Paid now, FAC-2025-0014')).toHaveValue('5 800,00');
  // in the cash: no proof, the cash account
  await button(page, 'Cash').click();
  await expect(booked2(page)).toContainText('5161');
  await expect(field(page, 'Transfer reference')).toHaveCount(0);
  await button(page, 'Transfer').click();
  await expect(booked2(page)).toContainText('5141');
  expect(psql(db, "SELECT count(*) FROM core.draft_entry WHERE label = 'Payment Hôtel Medina' AND status = 'draft'")).toBe('0');

  // kept while another page shows, and nothing sent
  await page.getByRole('link', { name: 'Home', exact: true }).click();
  await expect(page.locator('.nv')).toHaveCount(0);
  await page.getByRole('link', { name: 'Invoices', exact: true }).click();
  await button(page, 'Open FAC-2025-0010').click();
  await button(page, 'Record payment').click();
  await expect(field(page, 'Transfer reference')).toHaveValue('VIR 204518');
  await page.locator('input[type=file]').setInputFiles({ name: 'avis.pdf', mimeType: 'application/pdf', buffer: Buffer.from('%PDF-1.4 avis de credit') });
  await expect(page.getByText('avis.pdf', { exact: true })).toBeVisible();
  await button(page, 'Submit').click();
  const card = page.getByRole('article', { name: 'What is left' });
  await expect(card).toContainText('VIR 2045184 200,00Waits for a stamp');
  await expect(card).toContainText('Left to pay4 200,00');
  expect(api.calls.filter((c) => ['payment_draft', 'draft_submit'].includes(c))).toEqual(['payment_draft', 'draft_submit']);
  expect(lines(db, "d.piece_ref = 'VIR 204518'")).toBe('5141 10000.00 0.00 | 3421 0.00 10000.00');
  expect(psql(db, "SELECT c.filename FROM core.document c JOIN core.draft_entry d ON d.document_id = c.id WHERE d.piece_ref = 'VIR 204518'")).toBe('avis.pdf');

  // recorded again by mistake: nothing is left to give
  await button(page, 'Record payment').click();
  await expect(table(page).first()).toContainText('4 200,00 waits');
  await expect(field(page, 'Transfer reference')).toHaveValue('');
  await expect(page.getByText('Still to type', { exact: true })).toBeVisible();
  await button(page, 'Cancel').click();
  validated(db, 'VIR 204518');
  await open(page, db, OMAR);
  await expect(bar(page, 'FAC-2025-0010')).toContainText('paid');
  await expect(bar(page, 'FAC-2025-0014')).toContainText('1 400,00 left');
  await button(page, 'Open FAC-2025-0014').click();
  await expect(page.locator('.nv-dot')).toHaveText(['C']);
  await expect(button(page, /^(Record payment|Credit note)$/)).toHaveCount(0);
});

test('F4-84 a credit note on some lines: told, submitted, sent back, taken up again from its invoice', async ({ page }) => {
  test.setTimeout(90_000);
  const db = freshCopy('sync_june_0', 'f4_84');
  const made = callAs(db, AYA, 'inv', 'invoice_create', { invoice: { kind: 'sale', party_id: party(db, 'Acme SARL'), invoice_date: '2025-06-28', items: [
    { description: 'Meeting chairs', quantity: 12, unit_price: 450, tva_code: 'T20', account_no: '7111' }, { description: 'Side tables', quantity: 4, unit_price: 300, discount_pct: 10, tva_code: 'T20', account_no: '7111' }] } });
  expect(made.status, made.body).toBe(200);
  expect(callAs(db, AYA, 'core', 'draft_submit', { id: psql(db, "SELECT id FROM core.draft_entry WHERE piece_ref = 'INV-000020'") }).status).toBe(200);
  validated(db, 'INV-000020');
  const api = await open(page, db, AYA);
  await button(page, 'Open FAC-2025-0019').click();
  await button(page, 'Credit note').click();
  await expect(page.getByText('Which lines?', { exact: true })).toBeVisible();
  await field(page, 'Credited, Meeting chairs, line 1').fill('3');
  await field(page, 'Why, printed on it').fill('3 chairs came broken');
  await expect(sums(page)).toHaveText('Before TVA1 350,00TVA 20 %270,00Total1 620,00');
  const card = page.getByRole('article', { name: 'What it books' });
  await expect(card).toContainText('Left to pay7 776,00 before6 156,00');
  await expect(page.getByText('Same total', { exact: true })).toBeVisible();
  await field(page, 'Credited, Meeting chairs, line 1').fill('13');
  await expect(page.getByRole('alert')).toContainText('SYNC-INV-17');
  await expect(page.getByText('To fix', { exact: true })).toBeVisible();
  await button(page, 'Credit the whole invoice').click();
  await expect(sums(page)).toContainText('7 776,00');
  await field(page, 'Credited, Side tables, line 2').fill('');
  await field(page, 'Credited, Meeting chairs, line 1').fill('3');
  await expect(sums(page)).toContainText('1 620,00');
  await button(page, 'Submit').click();
  const left = page.getByRole('article', { name: 'What is left' });
  await expect(left).toContainText('INV-0000211 620,00Credit note, waits for a stamp');
  expect(lines(db, "d.piece_ref = 'INV-000021'")).toBe('7111 1350.00 0.00 | 4455 270.00 0.00 | 3421 0.00 1620.00');
  expect(api.calls.filter((c) => c === 'credit_note_create')).toHaveLength(1);

  await test.step('sent back: its maker takes it up from the invoice, lowers the price, submits in one go', async () => {
    const [id = '', version = ''] = psql(db, "SELECT id || ' ' || version FROM core.draft_entry WHERE piece_ref = 'INV-000021'").split(' ');
    expect(callAs(db, ILYAS, 'core', 'draft_reject', { id, version: Number(version), reason: 'We agreed on 100,00 off each' }).status).toBe(200);
    await open(page, db, AYA);
    await button(page, 'Open FAC-2025-0019').click();
    await expect(left).toContainText('Credit note, sent back');
    await button(page, 'INV-000021').click();
    await expect(page.getByRole('note')).toHaveText('Sent back by IlyasWe agreed on 100,00 off each');
    await expect(field(page, 'Credited, Meeting chairs, line 1')).toHaveValue('3');
    await expect(button(page, 'Save only')).toBeDisabled();
    await field(page, 'Price, Meeting chairs, line 1').fill('100');
    await expect(sums(page)).toContainText('360,00');
    await expect(button(page, 'Submit again')).toBeEnabled();
    await button(page, 'Submit again').click();
    await expect(left).toContainText('360,00Credit note, waits for a stamp');
    validated(db, 'INV-000021');
    await open(page, db, AYA);
    await button(page, 'Open FAC-2025-0019').click();
    await expect(left).toContainText('Left to pay7 416,00');
    await expect(left).toContainText('credit note');
  });

  await test.step('another, saved only, then discarded; on a phone the page does not scroll sideways', async () => {
    await button(page, 'Credit note').click();
    await expect(table(page).first()).toContainText('5 100,00 left to credit');
    await button(page, 'Credit all that is left').click();
    await expect(sums(page)).toContainText('7 416,00');
    await page.setViewportSize({ width: 390, height: 900 });
    await expect.poll(() => page.evaluate(() => document.documentElement.scrollWidth)).toBe(390);
    await page.setViewportSize({ width: 1440, height: 900 });
    await button(page, 'Save only').click();
    await expect(left).toContainText('Credit note, not submitted');
    await button(page, 'INV-000022').click();
    await button(page, 'Discard').click();
    await page.getByRole('article', { name: 'Discard' }).getByRole('button', { name: 'Discard', exact: true }).click();
    await expect(left).not.toContainText('INV-000022');
    expect(status(db, 'INV-000022')).toBe('discarded');
  });
});

test('F4-85 a supplier paid by cheque, then credited under its number; a submit refused leaves the draft on its way', async ({ page }) => {
  test.setTimeout(90_000);
  const db = freshCopy('sync_june_0', 'f4_85');
  await open(page, db, AYA);
  await page.getByRole('tab', { name: 'Suppliers', exact: true }).click();
  await button(page, 'Open AL-851').click();
  await button(page, 'Record payment').click();
  // the sum the database proposes comes first, or it could land in the middle of the typing
  await expect(field(page, 'Paid')).not.toHaveValue('');
  await field(page, 'Paid').fill('1000');
  await button(page, 'Cheque').click();
  await field(page, 'Cheque number').fill('000418');
  await expect(booked2(page)).toHaveText('Debit44111 000,00FournisseursCredit51411 000,00Banques (soldes débiteurs)');
  await expect(page.getByRole('article', { name: 'What it books' })).toContainText('You still owe Atlas Logistique4 400,00');
  await page.setViewportSize({ width: 390, height: 900 });
  await expect.poll(() => page.evaluate(() => document.documentElement.scrollWidth)).toBe(390);
  await page.setViewportSize({ width: 1440, height: 900 });
  await expect(button(page, 'Submit')).toBeEnabled();
  // June is closed while she types: the draft is made, its submit is refused
  psql(db, "SET session_replication_role = replica; UPDATE core.period SET status = 'closed' WHERE starts_on = '2025-06-01'");
  await button(page, 'Submit').click();
  await expect(page.getByRole('alert')).toContainText('SYNC-ECR-06');
  const left = page.getByRole('article', { name: 'What is left' });
  await expect(left).toContainText('0004181 000,00Not submitted');
  expect(psql(db, "SELECT count(*) FROM core.draft_entry WHERE piece_ref = '000418'")).toBe('1');
  // opened again, the form does not say the old refusal: the database says why, of what is typed now
  await button(page, 'Record payment').click();
  await expect(page.getByRole('listitem').filter({ hasText: 'SYNC-ECR-06' })).toBeVisible();
  await expect(page.getByRole('alert')).toHaveCount(0);
  await button(page, 'Cancel').click();
  await page.getByRole('link', { name: '000418', exact: true }).click();
  await expect(page.getByRole('complementary', { name: 'Selected entry' })).toContainText('000418');
  psql(db, "SET session_replication_role = replica; UPDATE core.period SET status = 'open' WHERE starts_on = '2025-06-01'");

  await open(page, db, AYA);
  await page.getByRole('tab', { name: 'Suppliers', exact: true }).click();
  await button(page, 'Open AL-851').click();
  await button(page, 'Credit note').click();
  await button(page, 'Credit the whole invoice').click();
  await expect(sums(page)).toContainText('2 520,00');
  await expect(button(page, 'Submit')).toBeDisabled();
  await field(page, 'Its number').fill('AV-77');
  await button(page, 'Submit').click();
  await expect(left).toContainText('AV-772 520,00Credit note, waits for a stamp');
  expect(psql(db, "SELECT supplier_number FROM inv.invoice WHERE kind = 'purchase_credit'")).toBe('AV-77');
});

test('F3-28 "Edit" in the Journal opens an invoice\'s draft in Invoices, a credit note on its lines, a purchase to send or discard; a payment\'s stays there', async ({ page }) => {
  test.setTimeout(90_000);
  const db = freshCopy('sync_june_0', 'f3_28');
  const sale = psql(db, "SELECT n.invoice_id FROM inv.invoice_number n WHERE n.ref = 'FAC-2025-0017'");
  sentBack(db);
  for (const [fn, args] of [
    ['credit_note_create', { invoice_id: sale, note: { invoice_date: '2025-06-27', items: [{ line_no: 1, unit_price: 600 }] } }],
    ['invoice_create', { invoice: { kind: 'purchase', party_id: party(db, 'Atlas Logistique'), supplier_number: 'AL-950', invoice_date: '2025-06-27', items: [{ description: 'Transport', quantity: 1, unit_price: 100, tva_code: 'T20', account_no: '6142' }] } }],
    ['payment_draft', { party_id: party(db, 'Sahara Foods'), allocate: [{ invoice_id: sale, amount: 500 }], method: 'transfer', reference: 'VIR-Z', date: '2025-06-27' }],
  ] as const) {
    const r = callAs(db, AYA, 'inv', fn, args);
    expect(r.status, r.body).toBe(200);
  }
  const edit = async (piece: string, day: RegExp) => {
    await page.getByRole('link', { name: 'Journal', exact: true }).click();
    await page.getByTitle(day).click();
    await page.getByRole('button', { name: new RegExp(`^${piece}`) }).click();
    await page.getByRole('complementary', { name: 'Selected entry' }).getByText('Edit', { exact: true }).click();
  };
  const api = await open(page, db, AYA);
  await edit('INV-000019', /^24 June/);
  await expect(page.getByRole('note')).toContainText('The price we agreed is 5 500,00');
  await field(page, 'Price, line 1').fill('5500');
  await expect(sums(page)).toContainText('6 600,00');
  await button(page, 'Submit again').click();
  await expect(page.getByText('Waits for a stamp', { exact: true })).toBeVisible();
  expect(status(db, 'INV-000019')).toBe('submitted');

  await edit('INV-000020', /^27 June/);
  await expect(field(page, 'Price, Goods, line 1')).toHaveValue('600,00');
  await expect(sums(page)).toContainText('720,00');
  await button(page, 'FAC-2025-0017').click();
  await expect(page.getByRole('article', { name: 'What is left' })).toContainText('Credit note, not submitted');

  await edit('AL-950', /^27 June/);
  await expect(page.locator('.header-headline')).toHaveText('You owe');
  await expect(page.getByText('Not submitted', { exact: true })).toBeVisible();
  await button(page, 'Submit').click();
  await expect(page.getByText('Waits for a stamp', { exact: true })).toBeVisible();
  await button(page, 'Withdraw').click();
  await button(page, 'Discard').click();
  await field(page, 'Why discard it (optional)').fill('Not ours');
  await page.getByRole('article', { name: 'Discard' }).getByRole('button', { name: 'Discard', exact: true }).click();
  await expect(page.getByRole('region', { name: 'Aged balance' })).toBeVisible();
  expect(status(db, 'AL-950')).toBe('discarded');

  await edit('VIR-Z', /^27 June/);
  await expect(page.getByRole('region', { name: 'Draft' })).toBeVisible();
  await expect(field(page, 'Piece reference')).toHaveValue('VIR-Z');
  expect(api.calls.filter((c) => c === 'draft_open')).toHaveLength(1);
});
