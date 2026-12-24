// F5.41 to F5.48: the Bank screen against the real database functions, on fresh copies of the june checkpoint.
import { expect, test, type Page } from '@playwright/test';
import { callAs, freshCopy, psql, serveBooks, type Api } from './support/books';

const ILYAS = ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'] as const;
const AYA = ['aya@sync-demo.ma', 'Aya-demo-2025'] as const;
const OMAR = ['omar@sync-demo.ma', 'Omar-demo-2025'] as const;

async function open(page: Page, db: string, who: readonly [string, string]): Promise<Api> {
  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  const api = await serveBooks(page, db, ...who);
  await page.goto('/bank');
  await expect(card(page)).toBeVisible();
  return api;
}
const card = (page: Page) => page.getByRole('region', { name: 'Statement against your books' });
const button = (page: Page, name: string | RegExp) => page.getByRole('button', { name, exact: true });
const row = (page: Page, text: string) => page.locator('.bk-row').filter({ hasText: text });

/** Ilyas validates every draft that waits. */
function stampAll(db: string) {
  for (const line of psql(db, `SELECT id || ' ' || version FROM core.draft_entry WHERE status = 'submitted' AND meta ? 'bank'`).split('\n').filter(Boolean)) {
    const [id, version] = line.split(' ');
    const done = callAs(db, ILYAS, 'core', 'draft_approve', { id, version: Number(version) });
    expect(done.status, done.body).toBe(200);
  }
}

test('F5-48 each line of June finds its entry, and the bank and the books meet', async ({ page }) => {
  test.setTimeout(120_000);
  const db = freshCopy('sync_june_0', 'f5_48');
  for (const who of [ILYAS, OMAR]) {
    await open(page, db, who);
    await expect(card(page).getByRole('button')).toHaveText(['Show']);
    await expect(button(page, /Add a statement/)).toHaveCount(0);
  }
  const api = await open(page, db, AYA);
  await expect(card(page)).toContainText('18 464,80 apart');

  // the transfer pays the invoice of its amount
  await row(page, 'VIR SAHARA FOODS').getByRole('button', { name: 'Match to invoice' }).click();
  await expect(row(page, 'VIR SAHARA FOODS')).toContainText('Waits for a stamp');
  // a draft that waited for its stamp is tied, and waits again
  await row(page, 'PRLV ENERGIE DU SOUSS').getByRole('button', { name: 'Match' }).click();
  await expect(row(page, 'PRLV ENERGIE DU SOUSS')).toContainText('Waits for a stamp');
  // an entry for the card fee, its TVA taken out of it by the database
  await row(page, 'FRAIS CARTE').getByRole('button', { name: 'Add entry' }).click();
  const form = page.getByRole('form', { name: 'Entry for FRAIS CARTE' });
  await form.getByLabel('Account', { exact: true }).fill('6147');
  await page.keyboard.press('Enter');
  await form.getByLabel('TVA in it').fill('T10');
  await page.keyboard.press('Enter');
  await expect(form).toContainText('59,09');
  await expect(form).toContainText('5,91');
  await form.getByRole('button', { name: 'Submit the entry' }).click();
  await expect(row(page, 'FRAIS CARTE')).toContainText('Waits for a stamp');
  expect(api.requests.filter((r) => r.fn === 'draft_link')).toHaveLength(3);
  expect(psql(db, 'SELECT count(*) FROM bank.match_group')).toBe(psql(db, 'SELECT count(*) FROM bank.match_group g WHERE g.id <= 29'));

  stampAll(db);
  await open(page, db, AYA);
  await expect(page.locator('.bk-row')).toHaveCount(1);
  await expect(card(page)).toContainText('In sync, 1 on its way');
  await expect(card(page)).toContainText('8 lines');
  await expect(page.getByRole('region', { name: 'From your books to the statement' })).toContainText('127 017,40');
  expect(psql(db, `SELECT open_amount FROM inv.v_invoice WHERE number = 'FAC-2025-0017'`)).toBe('0.00');

  // undone with its reason, the entry is offered to the line again; matched, the line folds away
  await button(page, 'Show').click();
  await page.getByRole('button', { name: 'Undo the match of FRAIS CARTE, 23/06/2025' }).click();
  await expect(button(page, 'Undo the match')).toBeDisabled();
  await page.getByLabel('Why undo it').fill('Wrong fee');
  await button(page, 'Undo the match').click();
  await expect(row(page, 'FRAIS CARTE')).toContainText('amount');
  await row(page, 'FRAIS CARTE').getByRole('button', { name: 'Match' }).click();
  await expect(page.locator('.bk-row.fold')).toHaveCount(1);
  await expect(page.locator('.bk-row')).toHaveCount(1);
  await expect(page.locator('.bk-big.snap')).toHaveCount(1);
  expect(psql(db, 'SELECT reason FROM bank.unmatch')).toBe('Wrong fee');
});

test('F5-49 a statement is read, shown, checked, then added; the latest one is removed with a reason', async ({ page }) => {
  test.setTimeout(120_000);
  const db = freshCopy('sync_june_0', 'f5_49');
  const api = await open(page, db, AYA);
  await button(page, 'Add a statement').click();
  const file = page.locator('input[type=file]');
  await file.setInputFiles({ name: 'juin.csv', mimeType: 'text/csv', buffer: Buffer.from('Date;Libellé;Montant\n28/06/2025;FRAIS;-10,00\n29/06/2025;VIREMENT;1.500\n') });
  await expect(page.getByRole('alert')).toContainText('1 line cannot be read: line 3, no amount that can be read');
  await page.getByLabel('Closing balance').fill('0');
  await expect(button(page, 'Add it')).toBeDisabled();

  await file.setInputFiles({ name: 'juin.csv', mimeType: 'text/csv', buffer: Buffer.from('Date;Libellé;Montant\n28/06/2025;CHQ 000417;-3 840,00\n29/06/2025;FRAIS CARTE;-20,00\n') });
  await expect(page.getByLabel('From', { exact: true })).toHaveValue('28/06/2025');
  await expect(page.getByLabel('To', { exact: true })).toHaveValue('29/06/2025');
  await expect(page.getByLabel('Opening balance')).toHaveValue('130 857,40');
  await page.getByLabel('Closing balance').fill('127 000');
  await button(page, 'Add it').click();
  await expect(page.getByRole('alert')).toContainText('SYNC-BNK-02');
  await page.getByLabel('Closing balance').fill('126 997,40');
  await button(page, 'Add it').click();
  await expect(card(page)).toContainText('up to 29/06/2025');
  await expect(row(page, 'CHQ 000417')).toContainText('2 days apart');
  await expect(row(page, 'Payment Imprimerie Nour')).toHaveCount(1);

  // by hand: the cheque with its entry, both sides added up by the database
  await button(page, 'Match by hand').click();
  await page.getByLabel('Pick CHQ 000417, −3 840,00').check();
  const hand = page.getByRole('region', { name: 'Match by hand' });
  await expect(hand).toContainText('3 840,00 apart');
  await page.getByLabel('Pick BQ-0029, −3 840,00').check();
  await hand.getByRole('button', { name: 'Match them' }).click();
  await expect(row(page, 'CHQ 000417')).toHaveCount(0);

  // F5.14: a statement with a matched line stays
  await button(page, 'Add a statement').click();
  const last = page.getByRole('region', { name: 'Latest statement' });
  await last.getByRole('button', { name: 'Remove it' }).click();
  await last.getByLabel('Why remove it').fill('Typed twice');
  await last.getByRole('button', { name: 'Remove the statement' }).click();
  await expect(page.getByRole('alert')).toContainText('SYNC-BNK-07');
  expect(callAs(db, AYA, 'bank', 'unmatch', { group_id: Number(psql(db, 'SELECT max(id) FROM bank.match_group')), reason: 'x' }).status).toBeLessThan(300);
  await last.getByRole('button', { name: 'Remove the statement' }).click();
  await expect(last).toContainText('releve-2025-06.csv');
  expect(api.requests.filter((r) => r.fn === 'statement_import').at(-1)?.args).toMatchObject({ opening: '130857.40', closing: '126997.40', lines: [{ op_date: '2025-06-28', label: 'CHQ 000417', ref: null, amount: '-3840.00' }, { op_date: '2025-06-29', label: 'FRAIS CARTE', ref: null, amount: '-20.00' }] });
});

test('F5-51 an entry refused at its last step is one draft, not one a click; a line taken meanwhile leaves none', async ({ page }) => {
  test.setTimeout(120_000);
  const db = freshCopy('sync_june_0', 'f5_51');
  await open(page, db, AYA);
  const live = () => psql(db, "SELECT count(*) FROM core.draft_entry WHERE label = 'FRAIS CARTE' AND status IN ('draft', 'submitted', 'rejected') AND created_at > now() - interval '1 hour'");
  const refuse = (fn: string, message: string, hint: string) => page.route(`**/api/rpc/${fn}`, (route) => route.fulfill({ status: 409, contentType: 'application/json', body: JSON.stringify({ code: 'PT409', message, details: null, hint }) }), { times: 1 });
  const form = page.getByRole('form', { name: 'Entry for FRAIS CARTE' });
  const before = Number(live());
  await row(page, 'FRAIS CARTE').getByRole('button', { name: 'Add entry' }).click();
  await form.getByLabel('Account', { exact: true }).fill('6147');
  await page.keyboard.press('Enter');
  await form.getByLabel('TVA in it').fill('T10');
  await page.keyboard.press('Enter');
  await expect(form).toContainText('59,09');
  await refuse('draft_link', 'This line has another draft', 'SYNC-BNK-06');
  await form.getByRole('button', { name: 'Submit the entry' }).click();
  await expect(form.getByRole('alert')).toContainText('SYNC-BNK-06');
  expect(Number(live())).toBe(before);

  await refuse('draft_submit', 'The TVA of this month is filed', 'SYNC-ECR-15');
  await form.getByRole('button', { name: 'Submit the entry' }).click();
  await expect(form).toHaveCount(0);
  await expect(page.getByRole('alert')).toContainText('SYNC-ECR-15');
  await expect(row(page, 'FRAIS CARTE')).toContainText('Not submitted');
  await expect(row(page, 'FRAIS CARTE').getByRole('link', { name: 'Open in Journal' })).toBeVisible();
  expect(Number(live())).toBe(before + 1);
});

test('F5-52 an overdrawn account takes its statement', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f5_52');
  const api = await open(page, db, AYA);
  await button(page, 'Add a statement').click();
  await page.locator('input[type=file]').setInputFiles({ name: 'juin.csv', mimeType: 'text/csv', buffer: Buffer.from('Date;Libellé;Montant\n28/06/2025;LOYER;-131 000,00\n') });
  await page.getByLabel('Closing balance').fill('-142,60');
  await page.keyboard.press('Tab');
  await expect(page.getByLabel('Closing balance')).toHaveValue('−142,60');
  await button(page, 'Add it').click();
  await expect(card(page)).toContainText('−142,60');
  expect(api.requests.find((r) => r.fn === 'statement_import')?.args).toMatchObject({ closing: '-142.60' });
  await button(page, 'Add a statement').click();
  await page.locator('input[type=file]').setInputFiles({ name: 'juin2.csv', mimeType: 'text/csv', buffer: Buffer.from('Date;Libellé;Montant\n29/06/2025;FRAIS;-10,00\n') });
  await expect(page.getByLabel('Opening balance')).toHaveValue('−142,60');
  await expect(page.getByLabel('Opening balance')).toHaveAttribute('aria-invalid', 'false');
});
