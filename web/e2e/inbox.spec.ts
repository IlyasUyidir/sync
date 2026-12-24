// F2.23 to F2.32: the Inbox against the real database functions, on fresh copies of the june checkpoint.
import { expect, test, type Locator, type Page } from '@playwright/test';
import { callAs, freshCopy, psql, serveBooks, type Api } from './support/books';

const AYA = ['aya@sync-demo.ma', 'Aya-demo-2025'] as const;
const ILYAS = ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'] as const;

async function openInbox(page: Page, db: string, who: readonly [string, string] = AYA): Promise<Api> {
  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  const api = await serveBooks(page, db, ...who);
  await page.goto('/inbox');
  await expect(page.getByRole('tab', { name: /^New/ })).toBeVisible();
  return api;
}

const button = (page: Page, name: string) => page.getByRole('button', { name, exact: true });
const field = (page: Page, name: string) => page.getByLabel(name, { exact: true });
const slips = (page: Page) => page.getByRole('tablist', { name: 'Papers' }).getByRole('tab');
const slip = (page: Page, name: string) => slips(page).filter({ hasText: name });
const card = (page: Page, name: string) => page.getByRole('article', { name, exact: true });
const mark = (page: Page) => page.locator('.ib-say');
const T = (page: Page) => page.getByRole('group', { name: 'Lines of the draft' });
async function choose(page: Page, at: Locator, text: string) {
  await at.fill(text);
  await page.keyboard.press('Enter');
}
const lines = (db: string, piece: string) => psql(db, `SELECT string_agg(concat_ws(' ', l.account_no, p.name, l.tax_code, l.debit, l.credit), ' | ' ORDER BY l.line_no)
  FROM core.draft_line l JOIN core.draft_entry d ON d.id = l.draft_id LEFT JOIN core.party p ON p.id = l.party_id WHERE d.piece_ref = '${piece}'`);
const drafts = (db: string) => Number(psql(db, 'SELECT count(*) FROM core.draft_entry'));
const doc = (db: string, name: string) => psql(db, `SELECT state FROM inbox.v_item WHERE filename = '${name}'`);

/** A PDF of `pages` pages, each a black square of its own size on white. */
function pdf(pages: number): Buffer {
  const kids = Array.from({ length: pages }, (_, i) => `${3 + 2 * i} 0 R`).join(' ');
  const body = Array.from({ length: pages }, (_, i) => {
    const s = `0 0 0 rg 100 100 ${100 * (i + 1)} 100 re f`;
    return `${3 + 2 * i} 0 obj <</Type/Page/Parent 2 0 R/MediaBox[0 0 595 842]/Contents ${4 + 2 * i} 0 R>> endobj ${4 + 2 * i} 0 obj <</Length ${s.length}>> stream\n${s}\nendstream endobj `;
  }).join('');
  return Buffer.from(`%PDF-1.4\n1 0 obj <</Type/Catalog/Pages 2 0 R>> endobj 2 0 obj <</Type/Pages/Kids[${kids}]/Count ${pages}>> endobj ${body}trailer <</Root 1 0 R>>`);
}
const PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAADElEQVR4nGP4z8AAAAMBAQCc479ZAAAAAElFTkSuQmCC', 'base64');
const file = (name: string, buffer: Buffer) => ({ name, mimeType: 'application/pdf', buffer });
const add = (page: Page) => page.locator('.ib-add input');
/** How many dark pixels the page on screen has. */
const dark = (page: Page) => page.locator('.paper-sheet canvas').evaluate((c: HTMLCanvasElement) => {
  const d = c.getContext('2d')?.getImageData(0, 0, c.width, c.height).data ?? [];
  let n = 0;
  for (let i = 0; i < d.length; i += 4) if ((d[i] ?? 255) < 60 && (d[i + 3] ?? 0) > 200) n++;
  return n / (c.width * c.height);
});

test('F2-20 a purchase is typed beside its paper, its lines shown before anything is written, then made', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f2_20');
  const api = await openInbox(page, db);
  const before = drafts(db);
  await expect(slips(page)).toHaveCount(4);
  await expect(page.getByRole('img', { name: 'Al Baraka F-88214.pdf' })).toBeVisible();
  await expect.poll(() => dark(page)).toBeGreaterThan(0.005);
  await expect(mark(page)).toHaveText('Who sent it?');
  await expect(button(page, 'Make the draft')).toBeDisabled();

  await choose(page, field(page, 'Supplier'), '0081 9453'.replace(' ', ''));
  await expect(field(page, 'Supplier')).toHaveValue('Al Baraka Market');
  await expect(page.locator('.ib-like')).toHaveText('like last 3');
  await expect(page.locator('.ib-like')).toHaveAttribute('title', 'Same template as 3 of your last 3 from this supplier');
  await expect(field(page, 'Expense account')).toHaveValue(/^6122 /);
  await field(page, 'Date').fill('23/06/2025');
  await field(page, 'Paper number').fill('F-88214');
  await field(page, 'What for').fill('Office supplies');
  await field(page, 'Before TVA').fill('2520');
  await field(page, 'Total on the paper').fill('2 700');
  await expect(mark(page)).toHaveText('Totals differ');
  await field(page, 'Before TVA').fill('2250');
  await expect(mark(page)).toHaveText('Totals match');
  await expect(T(page).locator('strong')).toHaveText(['2 250,00', '450,00', '2 700,00']);
  await expect(slip(page, 'Al Baraka')).toContainText('Started');
  await choose(page, field(page, 'Expense account'), '6125');
  await expect(page.locator('.ib-like')).toHaveCount(0);
  await expect(T(page).locator('b')).toHaveText(['6125', '34552', '4411']);
  expect([drafts(db), api.calls.includes('make_invoice')]).toEqual([before, false]);

  await button(page, 'Make the draft').click();
  // P9.6: the two halves meet, then the next paper opens
  await expect(page.locator('.ib-side.meet')).toHaveCount(2);
  await expect(page.getByRole('log')).toContainText('F-88214 drafted from Al Baraka F-88214.pdf2 700,00');
  await expect(slips(page)).toHaveCount(3);
  await expect(slip(page, 'Ticket')).toHaveAttribute('aria-selected', 'true');
  await expect(field(page, 'Supplier')).toHaveValue('');
  await expect(page.locator('.header-headline')).toHaveText('3 documents');
  expect(lines(db, 'F-88214')).toBe('6125 T20 2250.00 0.00 | 34552 T20 450.00 0.00 | 4411 Al Baraka Market 0.00 2700.00');
  expect(psql(db, 'SELECT description FROM inv.invoice_item ORDER BY invoice_id = (SELECT id FROM inv.invoice WHERE supplier_number = \'F-88214\') DESC LIMIT 1')).toBe('Office supplies');
  expect([drafts(db), doc(db, 'Al Baraka F-88214.pdf')]).toEqual([before + 1, 'drafted']);

  await page.getByRole('tab', { name: /^Drafted/ }).click();
  await expect(card(page, 'Made from this paper')).toContainText('F-88214Purchase Al Baraka Market23/06/2025, not submitted');
  await card(page, 'Made from this paper').getByRole('link', { name: 'Open in Journal' }).click();
  await expect(page.getByRole('complementary', { name: 'Selected entry' })).toContainText('F-88214');
  await expect(page.getByRole('complementary', { name: 'Selected entry' })).toContainText('Al Baraka F-88214.pdf');
});

test('F2-21 four files at once: the new one opens, and what became of the others is said', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f2_21');
  await openInbox(page, db);
  const known = Buffer.from(psql(db, "SELECT encode(content, 'base64') FROM core.document WHERE filename LIKE 'Al Baraka%'"), 'base64');
  const fresh = file('Atlas AL-931.pdf', pdf(1));
  await add(page).setInputFiles([file('copy.pdf', known), file('menu.docx', Buffer.from('PK')), fresh, file('scan.pdf', Buffer.alloc(5_242_881, '%PDF-')), { ...fresh, name: 'again.pdf' }]);
  const news = page.locator('.ib-new');
  await expect(news).toHaveText(['copy.pdf is already here, from AyaShow it', 'menu.docx Only PDF, JPEG or PNG filesSYNC-DOC-01Hide',
    'scan.pdf Files up to 5 MBSYNC-DOC-02Hide', 'again.pdf came twice, it is one paperShow it']);
  await expect(slips(page)).toHaveCount(5);
  await expect(slip(page, 'Atlas AL-931.pdf')).toHaveAttribute('aria-selected', 'true');
  await news.first().getByRole('button').click();
  await expect(slip(page, 'Al Baraka')).toHaveAttribute('aria-selected', 'true');
  await expect(news).toHaveCount(3);
  await news.first().getByRole('button').click();
  await expect(news).toHaveCount(2);

  // dropped anywhere on the page
  const data = await page.evaluateHandle(() => {
    const d = new DataTransfer();
    d.items.add(new File(['%PDF-1.4 dropped'], 'dropped.pdf', { type: 'application/pdf' }));
    return d;
  });
  await page.dispatchEvent('.rail', 'dragover', { dataTransfer: data });
  await expect(page.getByRole('region', { name: 'Add papers' })).toContainText('Drop them here');
  await page.dispatchEvent('.rail', 'drop', { dataTransfer: data });
  await expect(slip(page, 'dropped.pdf')).toHaveAttribute('aria-selected', 'true');
  expect(psql(db, "SELECT count(*) FROM core.document")).toBe('6');

  // F2.23: a second page, and back once its last paper is gone
  psql(db, `INSERT INTO core.document (filename, mime, size_bytes, content, sha256, created_by)
    SELECT 'n' || n || '.pdf', 'application/pdf', octet_length(b), b, sha256(b), (SELECT id FROM core.app_user WHERE role = 'accountant') FROM generate_series(1, 45) n, convert_to('%PDF-' || n, 'UTF8') b`);
  await openInbox(page, db);
  await expect(slips(page)).toHaveCount(50);
  await button(page, 'Next 50').click();
  await expect(slips(page)).toHaveText(['n45.pdfNew']);
  await button(page, 'Dismiss').click();
  await card(page, 'Dismiss').getByRole('button', { name: 'Not ours' }).click();
  await card(page, 'Dismiss').getByRole('button', { name: 'Dismiss' }).click();
  await expect(slips(page)).toHaveCount(50);
  await expect(page.getByRole('button', { name: /Next 50|First page/ })).toHaveCount(0);
});

test('F2-22 a paper that is not booked: dismissed with its reason, read by the finance manager, restored', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f2_22');
  await openInbox(page, db);
  await slip(page, 'Devis').click();
  await button(page, 'Dismiss').click();
  const ask = card(page, 'Dismiss');
  await expect(ask.getByRole('button', { name: 'Dismiss' })).toBeDisabled();
  await ask.getByLabel('Reason').fill(' ab ');
  await expect(ask.getByRole('button', { name: 'Dismiss' })).toBeDisabled();
  await ask.getByRole('button', { name: 'A quote' }).click();
  await ask.getByLabel('Reason').fill('A quote, not signed');
  await ask.getByRole('button', { name: 'Dismiss' }).click();
  await expect(slips(page)).toHaveCount(3);
  expect(doc(db, 'Devis Imprimerie Nour.pdf')).toBe('dismissed');

  await openInbox(page, db, ILYAS);
  await expect(card(page, 'Not drafted')).toContainText('An accountant books it');
  await expect(page.getByRole('button', { name: /Make the draft|Dismiss|Add papers/ })).toHaveCount(0);
  await expect(page.locator('input')).toHaveCount(0);
  await page.getByRole('tab', { name: /^Dismissed/ }).click();
  await expect(card(page, 'Dismissed')).toHaveText('A quote, not signedDismissed by Aya');

  await openInbox(page, db);
  await page.getByRole('tab', { name: /^Dismissed/ }).click();
  await button(page, 'Restore').click();
  await expect(slip(page, 'Devis')).toHaveAttribute('aria-selected', 'true');
  await expect(page.getByRole('tab', { name: /^New/ })).toHaveAttribute('aria-selected', 'true');
  expect(doc(db, 'Devis Imprimerie Nour.pdf')).toBe('new');

  // F2.18: a paper another accountant sent is theirs to dismiss
  await expect(button(page, 'Dismiss')).toBeVisible();
  psql(db, `ALTER TABLE core.document DISABLE TRIGGER USER; UPDATE core.document SET created_by = (SELECT id FROM core.app_user WHERE role = 'finance_manager') WHERE filename LIKE 'Devis%'; ALTER TABLE core.document ENABLE TRIGGER USER;`);
  await openInbox(page, db);
  await slip(page, 'Devis').click();
  await expect(page.locator('.paper-foot')).toContainText('from Ilyas');
  await expect(button(page, 'Make the draft')).toBeVisible();
  await expect(button(page, 'Dismiss')).toHaveCount(0);
});

test('F2-23 a supplier made while its paper waits', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f2_23');
  await openInbox(page, db);
  await field(page, 'Supplier').fill('Garage Tilila');
  await page.getByRole('option', { name: 'New supplier' }).click();
  const form = card(page, 'New supplier');
  await expect(form.getByLabel('Name')).toHaveValue('Garage Tilila');
  await expect(form).toContainText('Without its ICE, the TVA is not deducted');
  await form.getByLabel('ICE').fill('00561203000');
  await expect(form).toContainText('11 of 15 digits');
  await expect(form.getByRole('button', { name: 'Add supplier' })).toBeDisabled();
  await form.getByLabel('ICE').fill('008194530000810');
  await form.getByRole('button', { name: 'Add supplier' }).click();
  await expect(form.getByRole('alert')).toHaveText('Already exists: Al Baraka Market has this ICESYNC-REF-02');
  await form.getByLabel('ICE').fill('000 000 000 000 194');
  await form.getByLabel('City').fill('Agadir');
  await form.getByRole('button', { name: 'Add supplier' }).click();
  await expect(field(page, 'Supplier')).toHaveValue('Garage Tilila');
  expect(psql(db, "SELECT concat_ws(' ', kind, ice, is_professional, payment_terms_days, city) FROM core.party WHERE name = 'Garage Tilila'")).toBe('supplier 000000000000194 t 60 Agadir');
  await field(page, 'Date').fill('27/06/2025');
  await field(page, 'Paper number').fill('118');
  await choose(page, field(page, 'Expense account'), '6133');
  await field(page, 'Before TVA').fill('1200');
  await expect(T(page).locator('strong')).toHaveText(['1 200,00', '240,00', '1 440,00']);

  // another, without its ICE: the whole amount is the expense
  await field(page, 'Supplier').fill('Hammou');
  await page.keyboard.press('Enter');
  await card(page, 'New supplier').getByRole('button', { name: 'Add supplier' }).click();
  await expect(field(page, 'Supplier')).toHaveValue('Hammou');
  await expect(T(page).locator('strong')).toHaveText(['1 440,00', '1 440,00']);
  await button(page, 'Make the draft').click();
  await expect(page.getByRole('log')).toContainText('118 drafted');
  expect(lines(db, '118')).toBe('6133 T20 1440.00 0.00 | 4411 Hammou 0.00 1440.00');
});

test('F2-24 the viewer: a PDF from close and page by page, an image, and a file it cannot show', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f2_24');
  const errors: string[] = [];
  page.on('pageerror', (e) => errors.push(e.message));
  await openInbox(page, db);
  await add(page).setInputFiles(file('three.pdf', pdf(3)));
  await expect(page.locator('.paper-foot')).toContainText('1 of 3');
  await expect.poll(() => dark(page)).toBeCloseTo(0.02, 2);
  await expect(button(page, 'Page before')).toBeDisabled();
  await button(page, 'Page after').click();
  await expect.poll(() => dark(page)).toBeCloseTo(0.04, 2);
  await button(page, 'Page after').click();
  await expect(button(page, 'Page after')).toBeDisabled();
  await expect.poll(() => dark(page)).toBeCloseTo(0.06, 2);

  const whole = await page.locator('.paper-sheet canvas').boundingBox();
  await page.locator('.paper').click({ position: { x: 200, y: 400 } });
  const near = page.getByRole('group', { name: 'three.pdf, from close' });
  await expect.poll(async () => (await page.locator('.paper-sheet canvas').boundingBox())?.width ?? 0).toBeGreaterThan((whole?.width ?? 0) * 2);
  await expect.poll(() => near.evaluate((e) => e.scrollTop)).toBeGreaterThan(200);
  const top = await near.evaluate((e) => e.scrollTop);
  const box = await near.boundingBox();
  await page.mouse.move((box?.x ?? 0) + 200, (box?.y ?? 0) + 100);
  await page.mouse.down();
  await page.mouse.move((box?.x ?? 0) + 200, (box?.y ?? 0) + 200);
  await page.mouse.up();
  expect(await near.evaluate((e) => e.scrollTop)).toBeCloseTo(top - 100, 0);
  await button(page, 'Whole page').click();
  await expect(near).toHaveCount(0);

  await add(page).setInputFiles(file('photo.png', PNG));
  await expect(page.locator('.paper-sheet img')).toBeVisible();
  await add(page).setInputFiles(file('broken.pdf', Buffer.from('%PDF-1.7 nothing')));
  await expect(page.getByText('Can’t preview this file')).toBeVisible();
  await expect(page.getByRole('link', { name: 'Download' })).toHaveAttribute('download', 'broken.pdf');
  await button(page, 'In cash').click();
  await choose(page, field(page, 'Supplier'), 'souss carb');
  await field(page, 'Date').fill('25/06/2025');
  await field(page, 'Paper number').fill('T-1');
  await choose(page, field(page, 'Expense account'), '6142');
  await field(page, 'Before TVA').fill('400');
  await button(page, 'Make the draft').click();
  await expect(page.getByRole('log')).toContainText('T-1 drafted from broken.pdf');
  expect([lines(db, 'T-1'), errors]).toEqual(['6142 T20 400.00 0.00 | 34552 T20 80.00 0.00 | 5161 Souss Carburants 0.00 480.00', []]);
});

test('W.9 pdf.js is fetched when a paper opens, by no other page', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'w9');
  const files: string[] = [];
  page.on('request', (r) => { if (/pdf/.test(new URL(r.url()).pathname)) files.push(new URL(r.url()).pathname); });
  await serveBooks(page, db, ...AYA);
  await page.goto('/home');
  await expect(page.getByRole('tab', { name: /^Inbox/ })).toBeVisible();
  await page.waitForLoadState('networkidle');
  expect(files).toEqual([]);
  await page.getByRole('link', { name: 'Inbox' }).click();
  await expect(page.locator('.paper-sheet canvas')).toBeVisible();
  expect(files.some((f) => f.includes('vendor-pdf'))).toBe(true);
});

test('F2-25 what is typed is kept paper by paper; a refusal keeps it; one paper makes two drafts', async ({ page }) => {
  test.setTimeout(90_000);
  const db = freshCopy('sync_june_0', 'f2_25');
  await openInbox(page, db);
  await choose(page, field(page, 'Supplier'), 'al baraka');
  await field(page, 'Date').fill('03/06/2025');
  await field(page, 'Paper number').fill('F-87990');
  await field(page, 'Before TVA').fill('1850');
  await slip(page, 'Ticket').click();
  await expect(field(page, 'Supplier')).toHaveValue('');
  await button(page, 'In cash').click();
  await field(page, 'Paper number').fill('004512');
  await page.getByRole('link', { name: 'Journal' }).click();
  await expect(page.getByText('Week of')).toBeVisible();
  await page.getByRole('link', { name: 'Inbox' }).click();
  await expect(slips(page).locator('small')).toHaveText(['Started', 'Started', 'New', 'New']);
  await expect(field(page, 'Paper number')).toHaveValue('F-87990');
  await expect(field(page, 'Before TVA')).toHaveValue('1 850,00');

  await test.step('a number already booked: refused, all as typed', async () => {
    const before = drafts(db);
    await button(page, 'Make the draft').click();
    await expect(card(page, 'Draft').getByRole('alert')).toContainText('SYNC-INV-02');
    await expect(field(page, 'Paper number')).toHaveValue('F-87990');
    expect([drafts(db), doc(db, 'Al Baraka F-88214.pdf')]).toEqual([before, 'new']);
    // the refusal is this paper's
    await slip(page, 'Ticket').click();
    await expect(card(page, 'Draft').getByRole('alert')).toHaveCount(0);
    await expect(field(page, 'Paper number')).toHaveValue('004512');
    await expect(button(page, 'In cash')).toHaveAttribute('aria-pressed', 'true');
  });

  await test.step('a purchase, then its equipment, from the same paper', async () => {
    await slip(page, 'Al Baraka').click();
    await field(page, 'Paper number').fill('F-88214');
    await button(page, 'Make the draft').click();
    await expect(page.getByRole('log')).toContainText('F-88214 drafted');
    await page.getByRole('tab', { name: /^Drafted/ }).click();
    await button(page, 'Another draft from this paper').click();
    await button(page, 'Equipment').click();
    await choose(page, field(page, 'Supplier'), 'al baraka');
    // a kind picked by hand is not changed by what the supplier's last papers were
    await expect(button(page, 'Equipment')).toHaveAttribute('aria-pressed', 'true');
    await field(page, 'Date').fill('23/06/2025');
    await field(page, 'Paper number').fill('F-88214 B');
    await choose(page, field(page, 'Account'), '2355');
    await field(page, 'Before TVA').fill('6200');
    await expect(T(page).locator('b')).toHaveText(['2355', '34551', '4481']);
    await button(page, 'Make the draft').click();
    await expect(card(page, 'Made from this paper').locator('.ib-link')).toHaveCount(2);
    expect(lines(db, 'F-88214 B')).toBe('2355 T20 6200.00 0.00 | 34551 T20 1240.00 0.00 | 4481 Al Baraka Market 0.00 7440.00');
  });
});

test('F2-26 the draft made is what its fields show, and what is typed for a paper stays its own', async ({ page }) => {
  test.setTimeout(90_000);
  const db = freshCopy('sync_june_0', 'f2_26');
  psql(db, "INSERT INTO core.journal (code, label, kind) VALUES ('ACI', 'Imports', 'purchases'); INSERT INTO core.party (kind, name, is_professional) VALUES ('supplier', 'Hammou', false)");
  await openInbox(page, db);

  await test.step('a supplier being made is kept with its paper', async () => {
    await field(page, 'Supplier').fill('Garage Tilila');
    await page.getByRole('option', { name: 'New supplier' }).click();
    await field(page, 'ICE').fill('000000000000194');
    await slip(page, 'Ticket').click();
    await expect(card(page, 'New supplier')).toHaveCount(0);
    await slip(page, 'Al Baraka').click();
    await expect(field(page, 'ICE')).toHaveValue('000000000000194');
    await card(page, 'New supplier').getByRole('button', { name: 'Cancel' }).click();
  });

  await test.step('a bank fee has no supplier: one typed before neither stops it nor takes its TVA', async () => {
    await field(page, 'Date').fill('23/06/2025');
    await field(page, 'Before TVA').fill('100');
    await field(page, 'Paper number').fill('BP-1');
    await expect(field(page, 'Supplier')).toHaveValue('Garage Tilila');
    await button(page, 'Bank fee').click();
    await expect(T(page).locator('strong')).toHaveText(['100,00', '20,00', '120,00']);
    await button(page, 'On credit').click();
    await choose(page, field(page, 'Supplier'), 'hammou');
    await button(page, 'Bank fee').click();
    await button(page, 'Make the draft').click();
    await expect(page.getByRole('log')).toContainText('BP-1 drafted');
    expect(lines(db, 'BP-1')).toBe('6147 T20 100.00 0.00 | 34552 T20 20.00 0.00 | 5141 0.00 120.00');
  });

  await test.step('an account typed by hand stays with the next supplier, even the one suggested', async () => {
    await choose(page, field(page, 'Supplier'), 'atlas logistique');
    await expect(page.locator('.ib-like')).toBeVisible();
    const suggested = await field(page, 'Expense account').inputValue();
    await choose(page, field(page, 'Expense account'), suggested.slice(0, 4));
    const asked = page.waitForResponse('**/api/rpc/suggest');
    await choose(page, field(page, 'Supplier'), 'hammou');
    await asked;
    await expect(page.locator('.ib-like')).toHaveCount(0);
    await expect(field(page, 'Expense account')).toHaveValue(suggested);
    await field(page, 'Expense account').fill('');
  });

  await test.step('an invoice asks for no journal; a refusal shakes its own paper alone', async () => {
    await choose(page, field(page, 'Supplier'), 'al baraka');
    await field(page, 'Date').fill('03/06/2025');
    await field(page, 'Paper number').fill('F-87990');
    await field(page, 'Before TVA').fill('1850');
    await expect(card(page, 'Draft').getByRole('combobox', { name: 'Journal' })).toHaveCount(0);
    await button(page, 'Make the draft').click();
    await expect(card(page, 'Draft').getByRole('alert')).toContainText('SYNC-INV-02');
    await expect(page.locator('.ib-card.nope')).toHaveCount(1);
    await slip(page, 'Energie').click();
    await expect(page.locator('.ib-card.nope')).toHaveCount(0);
    await slip(page, 'Ticket').click();
  });

  await test.step('what is typed while the draft is made is not lost: it is not taken', async () => {
    await field(page, 'Paper number').fill('F-1');
    let free: () => void = () => undefined;
    const held = new Promise<void>((r) => { free = r; });
    await page.route('**/api/rpc/make_invoice', async (route) => { await held; await route.fallback(); }, { times: 1 });
    const sent = page.waitForRequest('**/api/rpc/make_invoice');
    await button(page, 'Make the draft').click();
    await sent;
    await field(page, 'Paper number').pressSequentially('23');
    await expect(field(page, 'Paper number')).toHaveValue('F-1');
    free();
    await expect(page.getByRole('log')).toContainText('F-1 drafted');
    expect(lines(db, 'F-1')).toBe('6122 T20 1850.00 0.00 | 34552 T20 370.00 0.00 | 4411 Al Baraka Market 0.00 2220.00');
  });
});

test('F2-27 files dropped while others are sent follow them; one a colleague just added is already here', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f2_27');
  psql(db, "INSERT INTO core.app_user (email, full_name, role, password_hash) SELECT 'lina@sync-demo.ma', 'Lina Alami', 'accountant', password_hash FROM core.app_user WHERE email = 'aya@sync-demo.ma'");
  await openInbox(page, db);
  expect(psql(db, `INSERT INTO core.document (filename, mime, size_bytes, sha256, content, created_by) SELECT 'lina.pdf', 'application/pdf', length(b), sha256(b), b, u.id
    FROM (SELECT '%PDF-1.4 two.pdf'::bytea AS b) x, core.app_user u WHERE u.email = 'lina@sync-demo.ma' RETURNING filename`)).toBe('lina.pdf');
  let free: () => void = () => undefined;
  const held = new Promise<void>((r) => { free = r; });
  await page.route('**/api/rpc/document_upload', async (route) => { await held; await route.fallback(); }, { times: 1 });
  const drop = (name: string) => page.evaluate((n) => {
    const t = new DataTransfer();
    t.items.add(new File([`%PDF-1.4 ${n}`], n, { type: 'application/pdf' }));
    window.dispatchEvent(new DragEvent('drop', { dataTransfer: t, cancelable: true }));
  }, name);
  const sent = page.waitForRequest('**/api/rpc/document_upload');
  await drop('one.pdf');
  await sent;
  await drop('two.pdf');
  await drop('three.pdf');
  free();
  await expect(page.locator('.ib-new')).toHaveText(['two.pdf is already here, from LinaShow it']);
  await expect(slip(page, 'one.pdf')).toHaveAttribute('aria-selected', 'true');
  expect([doc(db, 'one.pdf'), doc(db, 'three.pdf')]).toEqual(['new', 'new']);
});

test('F2-28 a draft made as its maker signed out leaves alone what the next session types', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f2_28');
  await openInbox(page, db);
  await choose(page, field(page, 'Supplier'), 'al baraka');
  await field(page, 'Date').fill('23/06/2025');
  await field(page, 'Paper number').fill('F-9');
  await field(page, 'Before TVA').fill('100');
  await expect(T(page).locator('strong')).toHaveText(['100,00', '20,00', '120,00']);
  let free: () => void = () => undefined;
  const held = new Promise<void>((r) => { free = r; });
  await page.route('**/api/rpc/make_invoice', async (route) => {
    // the books do it at once; the answer is what comes late
    const made = callAs(db, AYA, 'inbox', 'make_invoice', route.request().postDataJSON() as Record<string, unknown>);
    await held;
    await route.fulfill({ status: made.status, contentType: 'application/json', body: made.body });
  }, { times: 1 });
  const sent = page.waitForRequest('**/api/rpc/make_invoice');
  await button(page, 'Make the draft').click();
  await sent;
  await page.getByRole('button', { name: /^Account menu/ }).click();
  await page.getByRole('menuitem', { name: 'Sign out' }).click();
  await page.getByLabel('Email').fill(AYA[0]);
  await page.getByLabel('Password', { exact: true }).fill(AYA[1]);
  await page.getByRole('button', { name: 'Sign in' }).click();
  await page.getByRole('link', { name: 'Inbox' }).click();
  await page.getByRole('tab', { name: /^Drafted/ }).click();
  await button(page, 'Another draft from this paper').click();
  await field(page, 'Paper number').fill('F-9 B');
  const made = page.waitForResponse('**/api/rpc/make_invoice');
  free();
  expect((await made).status()).toBe(200);
  await page.getByRole('link', { name: 'Journal' }).click();
  await page.getByRole('link', { name: 'Inbox' }).click();
  await page.getByRole('tab', { name: /^Drafted/ }).click();
  await expect(field(page, 'Paper number')).toHaveValue('F-9 B');
});

test('F3-25 the Journal opens on the row another screen names', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f3_25');
  // the paper of an entry of March, of one of June, and of a draft
  const paper = (n: number) => {
    psql(db, `ALTER TABLE core.entry DISABLE TRIGGER USER; UPDATE core.entry SET document_id = (SELECT id FROM core.document ORDER BY created_at OFFSET ${n} LIMIT 1) WHERE piece_ref = '${n ? 'F-87990' : 'BA-0203'}'; ALTER TABLE core.entry ENABLE TRIGGER USER;`);
  };
  paper(0);
  paper(1);
  const third = psql(db, 'SELECT id FROM core.document ORDER BY created_at OFFSET 2 LIMIT 1');
  const made = callAs(db, AYA, 'inbox', 'make_draft', { document_id: third, template_code: 'BANK_FEE', params: { date: '2025-06-20', piece_ref: 'FR-1', items: [{ ht: '10', tva_code: 'T10', accounts: {} }] } });
  expect(made.status, made.body).toBe(200);
  const selected = page.getByRole('complementary', { name: 'Selected entry' });
  await openInbox(page, db);
  for (const [state, n, piece] of [['Posted', 0, 'BA-0203'], ['Posted', 1, 'F-87990'], ['Drafted', 0, 'FR-1']] as const) {
    const shows = psql(db, `SELECT coalesce((SELECT ref FROM core.entry WHERE piece_ref = '${piece}'), '${piece}')`);
    await page.getByRole('tab', { name: new RegExp(`^${state}`) }).click();
    // the latest first: June's paper, then March's
    await slips(page).nth(state === 'Posted' ? 1 - n : 0).click();
    await expect(card(page, 'Made from this paper')).toContainText(shows);
    await page.getByRole('link', { name: 'Open in Journal' }).click();
    await expect(selected).toContainText(shows);
    await page.getByRole('link', { name: 'Inbox' }).click();
  }
});
