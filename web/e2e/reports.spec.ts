// F7.28 to F7.31 and F11: the Reports screen and the files it makes, against the real database functions.
import { readFileSync } from 'node:fs';
import { expect, test, type Page } from '@playwright/test';
import excel from 'exceljs';
import { getDocument } from 'pdfjs-dist/legacy/build/pdf.mjs';
import { callAs, freshCopy, psql, serveBooks, type Api } from './support/books';

const ILYAS = ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'] as const;
const AYA = ['aya@sync-demo.ma', 'Aya-demo-2025'] as const;
const OMAR = ['omar@sync-demo.ma', 'Omar-demo-2025'] as const;
const POLICY = /Content-Security-Policy "([^"]+)"/.exec(readFileSync('../caddy/Caddyfile', 'utf8'))?.[1] ?? '';

async function open(page: Page, db: string, who: readonly [string, string], at = '/reports'): Promise<Api> {
  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  const api = await serveBooks(page, db, ...who);
  // the file engines run under the policy the app is served with (P1.7)
  await page.route((u) => u.pathname === at, async (route) => { const r = await route.fetch(); await route.fulfill({ response: r, headers: { ...r.headers(), 'content-security-policy': POLICY } }); });
  await page.goto(at);
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  return api;
}
const button = (page: Page, name: string | RegExp) => page.getByRole('button', { name, exact: true });

type File = { name: string; bytes: Buffer };
async function take(page: Page, engine: 'Export PDF' | 'Export Excel', item: RegExp | null): Promise<File> {
  const coming = page.waitForEvent('download');
  await button(page, engine).click();
  if (item) await page.getByRole('menuitem', { name: item }).click();
  const got = await coming;
  return { name: got.suggestedFilename(), bytes: readFileSync(await got.path()) };
}
async function textOf(f: File): Promise<string> {
  const doc = await getDocument({ data: new Uint8Array(f.bytes), verbosity: 0 }).promise;
  const pages = await Promise.all(Array.from({ length: doc.numPages }, async (_, i) => (await (await doc.getPage(i + 1)).getTextContent()).items.map((t) => ('str' in t ? t.str : '')).join(' ')));
  return pages.join('\n').replace(/[\u00a0\u202f]/g, ' ').replace(/\s+/g, ' ');
}
async function bookOf(f: File): Promise<excel.Workbook> {
  const book = new excel.Workbook();
  await book.xlsx.load(f.bytes as unknown as Parameters<typeof book.xlsx.load>[0]);
  return book;
}

test('F7-23 the statements, their drafts, their months and the accounts under a block', async ({ page }) => {
  test.setTimeout(120_000);
  const db = freshCopy('sync_june_0', 'f7_23');
  await open(page, db, OMAR);
  const link = page.getByRole('region', { name: 'Result link' });
  await expect(link).toContainText('111 640,00');
  await expect(button(page, 'Bank, 112 392,60')).toHaveAttribute('aria-pressed', 'true');
  await button(page, 'External charges, 7 380,00').click();
  const detail = page.getByRole('region', { name: 'Accounts in the selected block' });
  await expect(detail).toContainText('6142 Transports');
  await expect(detail).toContainText('6147 Services bancaires');
  await page.locator('.rp-blk.res').first().click();
  await expect(detail).toContainText('140 300,00');
  await expect(detail).toContainText('−28 660,00');

  // F7.1, F7.15
  await button(page, '3 drafts left out').click();
  await expect(page.getByText('Preview, not official')).toBeVisible();
  await expect(link).toContainText('115 142,63');
  await expect(button(page, 'Export PDF')).toBeDisabled();
  await button(page, '3 drafts included').click();
  await expect(link).toContainText('111 640,00');

  await button(page, 'June 2025').click();
  await expect(page.getByRole('menuitemradio')).toHaveCount(6);
  await page.getByRole('menuitemradio', { name: 'March 2025' }).click();
  await expect(page.getByText('Bilan, 31/03/2025')).toBeVisible();
  await expect(button(page, 'March 2025')).toBeVisible();

  await page.getByRole('tab', { name: 'Trial balance' }).click();
  await button(page, 'Open the ledger of 5141 Banques (soldes débiteurs)').click();
  const ledger = page.getByRole('region', { name: 'Ledger of 5141' });
  await expect(ledger.locator('tbody tr').first()).toContainText('01/01/2025');
  await expect(ledger.locator('tbody tr').last()).toContainText('/03/2025');
  await button(page, 'Trial balance').click();
  await expect(page.getByRole('region', { name: 'Trial balance' })).toBeVisible();
});

test('F11-1 F11-3 each file asks for its stamp first, reads at its seal, and keeps text as text', async ({ page }) => {
  test.setTimeout(240_000);
  const db = freshCopy('sync_june_0', 'f11_1');
  // a label a spreadsheet would run
  psql(db, `UPDATE core.party SET name = '=HYPERLINK("http://x","y")' WHERE name = 'Acme SARL'`);
  const api = await open(page, db, ILYAS);
  const files: File[] = [];
  const pdfs = [/^Income/, /^Balance/, /^Trial/, /^General/, /^Journals/, /^Aged/, /^Reconciliation/];
  for (const item of pdfs) {
    const from = api.requests.length;
    const f = await take(page, 'Export PDF', item);
    files.push(f);
    const asked = api.requests.slice(from).filter((r) => r.fn !== 'company_card');
    expect(asked[0]?.fn).toBe('export_log');
    const seal = (JSON.parse(asked[0]?.body ?? '{}') as { upto_seal: number }).upto_seal;
    expect(asked.length).toBeGreaterThan(1);
    for (const r of asked.slice(1)) expect(r.args.upto_seal, r.fn).toBe(seal);
  }
  const id = (n: number) => psql(db, `SELECT id FROM core.export_log ORDER BY id OFFSET ${n} LIMIT 1`);
  expect(files[0]?.name).toBe(`sync_cpc_20250101-20251231_${id(0)}.pdf`);
  expect(files[1]?.name).toBe(`sync_bilan_20250101-20250629_${id(1)}.pdf`);
  const [, bilan, trial] = files;
  if (!bilan || !trial) throw new Error('no file');
  const said = await textOf(bilan);
  for (const words of ['Sync Demo SARL', 'Au 29/06/2025', 'Banques, T.G. et C.C.P.', '112 392,60', '236 620,00', 'by Ilyas Bouazza', `Export ${id(1)}`, `chain head ${psql(db, 'SELECT left(encode(head_hash, \'hex\'), 16) FROM core.export_log ORDER BY id LIMIT 1')}`]) expect(said).toContain(words);
  expect(await textOf(trial)).toContain('État, TVA facturée');

  // F11.4, F11.5
  const book = await bookOf(await take(page, 'Export Excel', /^General ledger.*2025$/));
  const sheet = book.getWorksheet('General ledger');
  const cells: excel.Cell[] = [];
  sheet?.eachRow((r) => { r.eachCell((c) => { cells.push(c); }); });
  expect(cells.some((c) => c.type === excel.ValueType.Formula || c.type === excel.ValueType.Hyperlink)).toBe(false);
  expect(cells.some((c) => c.value === '=HYPERLINK("http://x","y")')).toBe(true);
  expect(cells.some((c) => c.type === excel.ValueType.Number && c.numFmt === '#,##0.00')).toBe(true);
  expect(book.getWorksheet('Stamp')?.getCell('B1').value).toBe(id(7));
  expect(book.description).toContain(`Export: ${id(7)}`);

  // F11.6
  const csv = (await take(page, 'Export Excel', /CSV$/)).bytes.toString('utf8');
  expect(csv).toContain(`"'=HYPERLINK(""http://x"",""y"")"`);
  expect(csv.split('\r\n').length).toBe(1 + Number(psql(db, `SELECT count(*) + count(DISTINCT l.account_no) FROM core.entry_line l`)) + 1);
});

test('F11-4 an invoice as PDF carries what the law asks, and Copy from the second one on', async ({ page }) => {
  test.setTimeout(120_000);
  const db = freshCopy('sync_june_0', 'f11_4');
  const [id = '', ref = ''] = psql(db, `SELECT i.id || '|' || n.ref FROM inv.invoice i JOIN inv.invoice_number n ON n.invoice_id = i.id JOIN core.party p ON p.id = i.party_id WHERE p.name = 'Acme SARL' AND i.kind = 'sale' ORDER BY n.number LIMIT 1`).split('|');
  // F4.21: what it was sent as, not what the party is today
  psql(db, `UPDATE core.party SET address = 'Moved away' WHERE name = 'Acme SARL'`);
  await open(page, db, AYA, '/invoices');
  const shows = async () => { await page.evaluate((x) => { history.pushState({ usr: { invoice: x }, key: 'k' }, '', '/invoices'); }, id); await page.reload(); };
  await shows();
  const file = await take(page, 'Export PDF', null);
  expect(file.name).toBe(`sync_invoice_${ref}_${psql(db, 'SELECT max(id) FROM core.export_log')}.pdf`);
  const first = await textOf(file);
  const seller = JSON.parse(psql(db, `SELECT seller FROM inv.invoice_snapshot WHERE invoice_id = '${id}'`)) as Record<string, string>;
  for (const words of [`Invoice ${ref}`, seller.name, seller.legal_form, seller.address, `ICE ${seller.ice ?? ''}`, `IF ${seller.if_number ?? ''}`, `TP ${seller.tp_number ?? ''}`, 'RC 51287', 'Acme SARL', '8, boulevard Hassan II',
    'ICE 002451380000205', 'Unit price HT', 'Total HT', 'TVA 20 %', 'Total TTC', 'Due', 'Payment within']) expect(first).toContain(words);
  expect(first).not.toContain('Copy');
  expect(first).not.toContain('Moved away');
  expect(await textOf(await take(page, 'Export PDF', null))).toContain('Copy');
  expect(callAs(db, ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'], 'inv', 'invoice_file', { invoice_id: '00000000-0000-0000-0000-000000000000' }).status).toBe(404);
});

test('F11-6 F11-7 a ledger too long for a PDF is refused there, and fits a workbook and a CSV', async ({ page }) => {
  test.setTimeout(240_000);
  const db = freshCopy('sync_june_0', 'f11_6');
  await open(page, db, OMAR);
  let lines = 5001;
  await page.route('**/api/rpc/ledger_lines', (route) => route.fulfill({ contentType: 'application/json', body: `{"count":${lines},"rows":[${Array.from({ length: lines }, (_, n) =>
    `{"account_no":"3421","entry_id":${n + 1},"ref":"VTE-${n + 1}","entry_date":"2025-06-01","journal_code":"VTE","label":"Sale to a customer","party_name":"Acme SARL","line_no":1,"debit":10.20,"credit":0.00,"balance":${n + 1}.20}`).join(',')}]}` }));
  await button(page, 'Export PDF').click();
  await page.getByRole('menuitem', { name: /^General ledger/ }).click();
  await expect(page.getByRole('alert')).toContainText('Too many lines for PDF; use Excel or CSV');
  lines = 5000;
  expect(await textOf(await take(page, 'Export PDF', /^General ledger/))).toContain('VTE-5000');
  lines = 50_000;
  const book = await bookOf(await take(page, 'Export Excel', /^General ledger.*2025$/));
  expect(book.getWorksheet('General ledger')?.lastRow?.getCell(3).value).toBe('VTE-50000');
  expect((await take(page, 'Export Excel', /CSV$/)).bytes.toString('utf8').split('\r\n')).toHaveLength(50_002);
});

test('F11-8 a name in Arabic prints in its own letters', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f11_8');
  psql(db, `UPDATE core.party SET name = 'شركة الأطلس' WHERE name = 'Acme SARL'`);
  await open(page, db, OMAR);
  const f = await take(page, 'Export PDF', /^Aged balance/);
  const doc = await getDocument({ data: new Uint8Array(f.bytes), verbosity: 0 }).promise;
  const items = (await (await doc.getPage(1)).getTextContent()).items.flatMap((t) => ('str' in t ? [t] : []));
  expect(items.map((t) => t.str).join('').normalize('NFKC')).toMatch(/[\u0621-\u064a]{4}/);
  expect(f.bytes.toString('latin1')).toContain('IBMPlexSansArabic');
});
