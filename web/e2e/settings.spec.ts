// F1.14 to F1.16: Settings against the real database functions, on a fresh copy of the june checkpoint.
import { expect, test, type Page } from '@playwright/test';
import { callAs, freshCopy, psql, serveBooks } from './support/books';

const ILYAS = ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'] as const;
const AYA = ['aya@sync-demo.ma', 'Aya-demo-2025'] as const;

async function open(page: Page, db: string, who: readonly [string, string]) {
  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  await serveBooks(page, db, ...who);
  await page.goto('/home');
  await page.getByRole('button', { name: /^Account menu/ }).click();
  await page.getByRole('menuitem', { name: 'Settings' }).click();
  await expect(page.getByRole('region', { name: 'Customers and suppliers' })).toBeVisible();
}
const button = (page: Page, name: string | RegExp) => page.getByRole('button', { name, exact: true });
const field = (page: Page, name: string) => page.getByRole('main').getByLabel(name, { exact: true });
// the part left stays a moment on a slow machine, with fields of the same names: the new one is waited for
async function part(page: Page, name: string) {
  const link = page.getByRole('navigation', { name: 'Settings' }).getByRole('link', { name, exact: true });
  await link.click();
  await expect(link).toHaveAttribute('aria-current', 'page');
}
const changed = (page: Page) => page.getByRole('region', { name: 'Changes' });

test('F1-17 the accountant corrects a customer and adds an account; what the books refuse is said', async ({ page }) => {
  test.setTimeout(120_000);
  const db = freshCopy('sync_june_0', 'f1_17');
  await open(page, db, AYA);
  await expect(page.getByRole('navigation', { name: 'Settings' }).getByRole('link')).toHaveText(['Customers and suppliers', 'Accounts']);
  await field(page, 'Search').fill('sahara');
  await button(page, 'Sahara Foods').click();
  await field(page, 'Pays after (days)').fill('150');
  await button(page, 'Save the changes').click();
  await expect(page.getByRole('alert')).toContainText('sector decree');
  await field(page, 'Pays after (days)').fill('90');
  await button(page, 'Save the changes').click();
  await expect(changed(page)).toContainText('payment terms days: 60 → 90');
  await expect(page.getByRole('row', { name: /Sahara Foods/ })).toContainText('90 days');
  await button(page, 'Set inactive').click();
  await expect(page.getByRole('alert')).toContainText('SYNC-REF-05');
  await button(page, 'New one').click();
  await field(page, 'Name').fill('Café Argana');
  await expect(page.getByText('None: a person, not a company')).toBeVisible();
  await button(page, 'Add them').click();
  await field(page, 'Search').fill('argana');
  await expect(page.getByRole('row', { name: /Café Argana/ })).toContainText('No ICE');

  await part(page, 'Accounts');
  await field(page, 'Search').fill('fournitures');
  await button(page, '6125').click();
  await field(page, 'Number').fill('61253');
  await expect(page.getByText(/^Under 6125 /)).toBeVisible();
  await field(page, 'Name').fill('Papier');
  await button(page, 'Add the account').click();
  await expect(changed(page)).toContainText('Added');
  expect(psql(db, "SELECT parent || ' ' || label FROM core.account WHERE number = '61253'")).toBe('6125 Papier');
  await page.goto('/settings/company');
  await expect(page.locator('main')).toContainText('Not allowed for your role');
});

test('F1-18 the finance manager sets the company, a bank, its file and its rule, TVA, a template and the checklist', async ({ page }) => {
  test.setTimeout(150_000);
  const db = freshCopy('sync_june_0', 'f1_18');
  await open(page, db, ILYAS);
  await button(page, 'Acme SARL').click();
  const coming = page.waitForEvent('download');
  await button(page, 'Export PDF').click();
  expect((await coming).suggestedFilename()).toMatch(/^sync_party_data_Acme-SARL_\d+\.pdf$/);

  await part(page, 'Company');
  await field(page, 'Phone').fill('0528 00 00 01');
  await button(page, 'Save the changes').click();
  await expect(changed(page)).toContainText('phone: 0528 21 40 50 → 0528 00 00 01');

  await part(page, 'Accounts');
  await field(page, 'Number').fill('51412');
  await field(page, 'Name').fill('Second bank');
  await button(page, 'Add the account').click();
  await expect(changed(page)).toContainText('Added');
  await part(page, 'Journals');
  await field(page, 'Code').fill('bqb');
  await field(page, 'Name').fill('Second bank');
  await field(page, 'Kind').selectOption('Bank');
  await field(page, 'Its account').fill('51412');
  await button(page, 'Add the journal').click();
  await expect(page.getByRole('row', { name: /^BQB/ })).toContainText('51412');

  await part(page, 'Bank accounts');
  await button(page, 'New bank account').click();
  await field(page, 'Bank').fill('Crédit du Souss');
  await field(page, 'RIB').fill('011 780 0000123456789012 34');
  await button(page, 'Save').click();
  await expect(page.getByRole('alert')).toContainText('RIB key is wrong');
  await field(page, 'RIB').fill(psql(db, "SELECT x || lpad((97 - ((x || '00')::numeric % 97))::text, 2, '0') FROM (SELECT '0117800000123456789012') y(x)"));
  await button(page, 'Save').click();
  await expect(page.getByRole('region', { name: 'Bank accounts' })).toContainText('51412, journal BQB');
  await button(page, 'New file format').click();
  await field(page, 'Name').fill('Souss CSV');
  await field(page, 'Bank account').selectOption('51412 Crédit du Souss');
  await page.getByLabel('Debit and credit in two columns').check();
  await field(page, 'Debit, column').fill('4');
  await field(page, 'Credit, column').fill('5');
  await button(page, 'Save').click();
  await expect(button(page, 'Souss CSV')).toBeVisible();
  expect(psql(db, "SELECT concat_ws(' ', account_no, coalesce(col_amount::text, '-'), col_debit, col_credit) FROM bank.import_profile WHERE name = 'Souss CSV'")).toBe('51412 - 4 5');

  await part(page, 'Bank rules');
  await button(page, 'New rule').click();
  await field(page, 'A line that says').fill('FRAIS');
  await field(page, 'Is').selectOption('Bank fee');
  await button(page, 'Save').click();
  await expect(page.getByRole('row', { name: /^FRAIS/ })).toContainText('Bank fee');

  await part(page, 'TVA');
  const counted = page.getByRole('form', { name: 'Change how TVA is counted' });
  await counted.getByLabel('Counted').selectOption('When invoiced (débits)');
  await counted.getByLabel('From (first of a month)').fill('01/06/2025');
  await counted.getByLabel('Option declared on').fill('10/05/2025');
  await counted.getByRole('button').click();
  await expect(counted.getByRole('alert')).toContainText('SYNC-TVA-05');
  await counted.getByLabel('From (first of a month)').fill('01/08/2025');
  await counted.getByRole('button').click();
  await expect(page.getByRole('region', { name: 'How TVA is counted' })).toContainText('from 01/08/2025 Later');
  const rate = page.getByRole('form', { name: 'New rate' });
  await rate.getByLabel('Rate (%)').fill('12,5');
  await rate.getByLabel('From').fill('01/09/2025');
  await rate.getByLabel('Why').fill('Test');
  await rate.getByRole('button').click();
  await expect(page.getByRole('region', { name: 'TVA rates' })).toContainText('12,5 % from 01/09/2025');

  await part(page, 'Templates');
  await button(page, 'Bank fee').click();
  await button(page, 'Change it').click();
  await field(page, 'Name').fill('Bank charges');
  await button(page, 'Publish').click();
  await expect(page.getByRole('row', { name: /^Bank charges/ })).toContainText('2');
  expect(psql(db, "SELECT string_agg(concat_ws(' ', side, account_source, coalesce(account_no, allowed_prefix), amount_kind), ', ' ORDER BY line_no) FROM core.template_line WHERE template_code = 'BANK_FEE' AND template_version = 2"))
    .toBe(psql(db, "SELECT string_agg(concat_ws(' ', side, account_source, coalesce(account_no, allowed_prefix), amount_kind), ', ' ORDER BY line_no) FROM core.template_line WHERE template_code = 'BANK_FEE' AND template_version = 1"));

  await part(page, 'Close checklist');
  await field(page, 'What is ticked').fill('Loyer payé');
  await button(page, 'Add the item').click();
  await button(page, 'Stop asking: Payroll booked').click();
  await expect(page.getByRole('row', { name: /^Payroll booked/ })).toContainText('Off');
  expect(psql(db, 'SELECT string_agg(code, \' \' ORDER BY code) FROM close.checklist_item WHERE active AND scope = \'month\'')).toBe('cash_counted loyer_paye');
});

test('F1-19 what a colleague saved while a form was open stays', async ({ page }) => {
  test.setTimeout(120_000);
  const db = freshCopy('sync_june_0', 'f1_19');
  await open(page, db, ILYAS);
  await part(page, 'Company');
  await field(page, 'Phone').fill('0528 00 00 02');
  expect(callAs(db, ILYAS, 'core', 'company_update', { fields: { ice: '000000000000291' } }).status).toBeLessThan(300);
  await button(page, 'Save the changes').click();
  await expect(changed(page)).toContainText('0528 00 00 02');
  expect(psql(db, "SELECT ice || ' ' || phone FROM core.company")).toBe('000000000000291 0528 00 00 02');
  await expect(field(page, 'ICE')).toHaveValue('000000000000291');
  await expect(button(page, 'Save the changes')).toBeDisabled();

  await part(page, 'Customers and suppliers');
  await button(page, 'Acme SARL').click();
  await field(page, 'City').fill('Fès ');
  psql(db, "UPDATE core.party SET phone = '0522 11' WHERE name = 'Acme SARL'");
  await button(page, 'Save the changes').click();
  await expect(changed(page)).toContainText('Fès');
  expect(psql(db, "SELECT city || ' ' || phone FROM core.party WHERE name = 'Acme SARL'")).toBe('Fès 0522 11');

  await part(page, 'Bank rules');
  await button(page, 'New rule').click();
  await field(page, 'A line that says').fill('FRAIS');
  await field(page, 'Is').selectOption('Bank fee');
  await button(page, 'Save').click();
  await button(page, 'FRAIS').click();
  await field(page, 'Tried').fill('7');
  psql(db, "UPDATE bank.rule SET pattern = 'FRAIS CARTE' WHERE pattern = 'FRAIS'");
  await button(page, 'Save').click();
  await expect(button(page, 'FRAIS CARTE')).toBeVisible();
  expect(psql(db, "SELECT priority || ' ' || pattern FROM bank.rule WHERE pattern LIKE 'FRAIS%'")).toBe('7 FRAIS CARTE');
});
