// F3.9, F3.10, F3.11: the Journal's validations against the real database functions, on fresh copies of the june checkpoint.
import { expect, test, type Page } from '@playwright/test';
import { callAs, freshCopy, psql, serveBooks, type Api } from './support/books';

const ILYAS = ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'] as const;
const AYA = ['aya@sync-demo.ma', 'Aya-demo-2025'] as const;
const OMAR = ['omar@sync-demo.ma', 'Omar-demo-2025'] as const;

async function openJournal(page: Page, db: string): Promise<Api> {
  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  const api = await serveBooks(page, db, ...ILYAS);
  await page.goto('/journal');
  await expect(page.getByText('Week of')).toBeVisible();
  return api;
}

const status = (db: string, piece: string) => psql(db, `SELECT status FROM core.draft_entry WHERE piece_ref = '${piece}'`);
const skipped = (page: Page) => page.getByRole('status');
const panel = (page: Page) => page.getByRole('complementary', { name: 'Selected entry' });

test('F3-3 "Validate all" validates what it may, and reports own, changed and not submitted drafts as skipped, with the reason', async ({ page }) => {
  test.setTimeout(60_000);
  await test.step('June as is: the two submitted drafts validated, the saved one skipped as not submitted', async () => {
    const db = freshCopy('sync_june_0', 'f3_3_june');
    await openJournal(page, db);
    await page.getByRole('button', { name: 'Validate all 3', exact: true }).click();
    await expect(skipped(page)).toHaveText('Skipped 1: Printing, not submitted');
    expect([status(db, 'INV-000019'), status(db, 'ES-25-0624')]).toEqual(['posted', 'posted']);
    await expect(page.getByRole('button', { name: 'Validate all 1', exact: true })).toBeVisible();
    await expect(page.locator('.mini')).toHaveCount(2);
  });

  await test.step('one changed since the month was read, one the finance manager made: both skipped with their reason, the books unchanged for them', async () => {
    const db = freshCopy('sync_june_0', 'f3_3_skips');
    await openJournal(page, db);
    // after the month was read: the electricity draft gets a new version (as an edit gives it), and the invoice's draft is
    // said to be Ilyas's own
    psql(db, "UPDATE core.draft_entry SET version = version + 1 WHERE piece_ref = 'ES-25-0624'");
    psql(db, "UPDATE core.draft_entry SET created_by = (SELECT id FROM core.app_user WHERE email = 'ilyas@sync-demo.ma') WHERE piece_ref = 'INV-000019'");
    await page.getByRole('button', { name: 'Validate all 3', exact: true }).click();
    await expect(skipped(page)).toHaveText('Skipped 3: Printing, not submitted; INV-000019, your own; ES-25-0624, changed');
    expect([status(db, 'INV-000019'), status(db, 'ES-25-0624')]).toEqual(['submitted', 'submitted']);
    await expect(page.getByRole('alert')).toHaveCount(0);
    await expect(page.locator('.mini')).toHaveCount(0);
  });
});

test('F3-6 validating a draft the maker has withdrawn → SYNC-ECR-10, and the panel reloads it', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f3_6');
  await openJournal(page, db);
  await page.getByRole('button', { name: 'INV-000019 Acme SARL Sale Acme SARL 6 360,00', exact: true }).click();
  const r = callAs(db, AYA, 'core', 'draft_withdraw', { id: psql(db, "SELECT id FROM core.draft_entry WHERE piece_ref = 'INV-000019'") });
  expect(r.status, r.body).toBe(200);
  await panel(page).getByRole('button', { name: 'Validate', exact: true }).click();
  await expect(page.getByRole('alert')).toHaveText('Wrong state for this action (e.g. already validated)SYNC-ECR-10');
  // F3.11: the books read again: the draft still shows, its stamp not played, and it stays selected
  await expect(panel(page)).toContainText('INV-000019');
  await expect(panel(page).locator('.stampin')).toHaveCount(0);
  expect(status(db, 'INV-000019')).toBe('draft');

  await test.step('a validation refused as the finance manager\'s own draft reloads it too', async () => {
    const own = freshCopy('sync_june_0', 'f3_6_own');
    const api = await openJournal(page, own);
    psql(own, "UPDATE core.draft_entry SET created_by = (SELECT id FROM core.app_user WHERE email = 'ilyas@sync-demo.ma') WHERE piece_ref = 'INV-000019'");
    await page.getByRole('button', { name: 'INV-000019 Acme SARL Sale Acme SARL 6 360,00', exact: true }).click();
    await panel(page).getByRole('button', { name: 'Validate', exact: true }).click();
    await expect(page.getByRole('alert')).toContainText('SYNC-PERM-02');
    await expect.poll(() => api.calls.slice(api.calls.lastIndexOf('draft_approve'))).toEqual(['draft_approve', 'journal_month']);
  });
});

test('F3-4 reject without a reason → refused', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f3_4');
  const api = await openJournal(page, db);
  // a validation first: its stamp must not play again when another draft is sent back (P9.6)
  await page.getByRole('button', { name: /^ES-25-0624 .* 430,20$/ }).click();
  await panel(page).getByRole('button', { name: 'Validate', exact: true }).click();
  await expect(page.locator('.mini')).toHaveCount(1);
  await page.getByRole('button', { name: 'INV-000019 Acme SARL Sale Acme SARL 6 360,00', exact: true }).click();
  await panel(page).getByRole('button', { name: 'Send back', exact: true }).click();
  const send = panel(page).getByRole('button', { name: 'Send back', exact: true });
  const reason = panel(page).getByLabel('Why it goes back');
  await expect(send).toBeDisabled();
  for (const r of ['          ', '   Too short   ']) {
    await reason.fill(r);
    await expect(send).toBeDisabled();
  }
  await expect(panel(page)).toContainText('1 more character');
  await reason.fill('Ten chars!');
  await expect(send).toBeEnabled();
  await reason.fill('');
  await expect(send).toBeDisabled();
  await send.click({ force: true });
  expect(api.calls).not.toContain('draft_reject');
  // the database refuses it too, from any client
  const id = psql(db, "SELECT id FROM core.draft_entry WHERE piece_ref = 'INV-000019'");
  const version = psql(db, "SELECT version FROM core.draft_entry WHERE piece_ref = 'INV-000019'");
  for (const r of ['', '   ', 'Too short']) {
    const a = callAs(db, ILYAS, 'core', 'draft_reject', { id, version, reason: r });
    expect([a.status, a.body.includes('SYNC-PER-04')], r).toEqual([422, true]);
  }
  expect(status(db, 'INV-000019')).toBe('submitted');
  // F3.18: with its reason, the draft goes back to its maker and shows why
  await reason.fill('The amount is 6 630,00 on the invoice');
  await send.click();
  await expect(panel(page).locator('.sent-back')).toHaveText('Sent backThe amount is 6 630,00 on the invoice');
  expect(status(db, 'INV-000019')).toBe('rejected');
  await expect(panel(page).getByLabel('Why it goes back')).toHaveCount(0);
  await expect(page.locator('.mini')).toHaveCount(0);
});

test('F3-12 Reverse shows the mirror first; the reversal waits submitted; once validated, the entry is struck and names it', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f3_12');
  const reversal = () => psql(db, "SELECT status FROM core.draft_entry WHERE label = 'Reversal of ACH-0015'");
  const row = page.getByRole('button', { name: 'ACH-0015 Atlas Logistique Purchase Atlas Logistique 2 880,00', exact: true });

  await test.step('Aya: the mirror lines, then the reversal draft, submitted', async () => {
    await page.context().clearCookies();
    await serveBooks(page, db, ...AYA);
    await page.goto('/journal');
    await page.getByRole('button', { name: 'T 19', exact: true }).click();
    await row.click();
    await panel(page).getByRole('button', { name: 'Reverse', exact: true }).click();
    await expect(panel(page).locator('.mirror-head')).toHaveText('Reversal of ACH-001529/06/2025');
    // each amount in its column: 4411 now on the debit side, 6142 and 34552 on the credit side
    const cells = await panel(page).locator('.mirror .line').evaluateAll((ls) =>
      ls.map((l) => [...l.children].map((c) => c.textContent?.trim() ?? '')).map(([name = '', d, c]) => [name.split(' ')[0], d, c]));
    expect(cells).toEqual([['4411', '2 880,00', ''], ['6142', '', '2 400,00'], ['34552', '', '480,00']]);
    expect(reversal()).toBe('');
    await panel(page).getByRole('button', { name: 'Reverse', exact: true }).click();
    await expect(panel(page).locator('.sel-meta')).toContainText('29/06/2025');
    // F3.17: the panel follows the reversal draft, and its day shows
    await expect(page.locator('.strip-day[aria-pressed="true"] .strip-d')).toHaveText('29');
    expect(reversal()).toBe('submitted');
    await page.getByRole('button', { name: 'T 19', exact: true }).click();
    await row.click();
    await expect(panel(page).locator('.reversed-by')).toHaveText('reversal waiting');
    await expect(panel(page).getByRole('button', { name: 'Reverse', exact: true })).toHaveCount(0);
  });

  await test.step('reversed meanwhile in another session: the refusal, then the books read again show it waiting', async () => {
    await page.getByRole('button', { name: 'T 12', exact: true }).click();
    await page.getByRole('button', { name: /^CAI-0001 .* 960,00$/ }).click();
    await panel(page).getByRole('button', { name: 'Reverse', exact: true }).click();
    const id = psql(db, "SELECT id FROM core.entry WHERE ref = 'CAI-0001'");
    expect(callAs(db, AYA, 'core', 'entry_reverse', { entry_id: id }).status).toBe(200);
    await panel(page).getByRole('button', { name: 'Reverse', exact: true }).click();
    await expect(page.getByRole('alert')).toContainText('SYNC-ECR-11');
    await expect(panel(page).locator('.sel-actions')).toHaveText('reversal waiting');
    await expect(panel(page).locator('.mirror')).toHaveCount(0);
  });

  await test.step('a plugin refusal shows as returned, and nothing is written', async () => {
    await page.getByRole('button', { name: 'T 26', exact: true }).click();
    await page.getByRole('button', { name: 'BQ-0029 Imprimerie Nour Payment Imprimerie Nour 3 840,00', exact: true }).click();
    await panel(page).getByRole('button', { name: 'Reverse', exact: true }).click();
    await panel(page).getByRole('button', { name: 'Reverse', exact: true }).click();
    await expect(page.getByRole('alert')).toHaveText(/^Line is matched \(allocation \d+\); unmatch it firstSYNC-INV-10$/);
    expect(psql(db, "SELECT count(*) FROM core.draft_entry WHERE label = 'Reversal of BQ-0029'")).toBe('0');
  });

  await test.step('Ilyas validates the reversal: ACH-0015 struck once, named by its reversal', async () => {
    await openJournal(page, db);
    await page.getByRole('button', { name: / Atlas Logistique Reversal of ACH-0015 2 880,00$/ }).click();
    await panel(page).getByRole('button', { name: 'Validate', exact: true }).click();
    await expect(panel(page).locator('.stampin')).toHaveCount(1);
    expect(reversal()).toBe('posted');
    const ref = psql(db, "SELECT ref FROM core.entry WHERE label = 'Reversal of ACH-0015'");
    await page.evaluate(() => {
      const w = window as unknown as { starts: number };
      w.starts = 0;
      document.addEventListener('animationstart', (e) => { if (e.animationName === 'strike') w.starts += 1; }, true);
    });
    const starts = () => page.evaluate(() => (window as unknown as { starts: number }).starts);
    // kept across screens until the entry first shows
    await page.getByRole('link', { name: 'Inbox' }).click();
    await page.getByRole('link', { name: 'Journal' }).click();
    await page.getByRole('button', { name: 'T 19', exact: true }).click();
    const play = page.locator('.item .strike.play');
    expect(await play.evaluate((el) => { const c = getComputedStyle(el); return [c.animationName, c.animationDuration, c.animationDelay, c.animationTimingFunction]; }))
      .toEqual(['strike', '0.5s', '0.1s', 'cubic-bezier(0.6, 0, 0.3, 1)']);
    await expect.poll(starts).toBe(1);
    await row.click();
    await expect(panel(page).locator('.reversed-by')).toHaveText(`reversed by ${ref}`);
    // once: shown again, or under reduced motion, it is drawn at once
    await page.getByRole('button', { name: 'T 26', exact: true }).click();
    await page.getByRole('button', { name: 'T 19', exact: true }).click();
    await page.emulateMedia({ reducedMotion: 'reduce' });
    await page.getByRole('button', { name: 'T 26', exact: true }).click();
    await page.emulateMedia({ reducedMotion: 'no-preference' });
    await page.getByRole('button', { name: 'T 19', exact: true }).click();
    await expect(page.locator('.item .strike')).toHaveCount(1);
    await expect(page.locator('.strike.play')).toHaveCount(0);
    await page.waitForTimeout(700);
    expect(await starts()).toBe(1);
  });
});

const lines = (page: Page) => page.getByRole('region', { name: 'Lines' }).locator('button.lrow');

async function openAs(page: Page, db: string, who: readonly [string, string]): Promise<Api> {
  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  const api = await serveBooks(page, db, ...who);
  await page.goto('/journal');
  await expect(page.getByText('Week of')).toBeVisible();
  return api;
}

test('F3-14 the List view: filters narrow the lines, Clear brings them back, a line opens its entry, Reverse leaves it waiting', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f3_14');
  await openAs(page, db, AYA);
  await page.getByRole('group', { name: 'View' }).getByRole('button', { name: 'List', exact: true }).click();
  const june = Number(psql(db, "SELECT count(*) FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id WHERE e.entry_date BETWEEN '2025-06-01' AND '2025-06-30'"));
  await expect(lines(page)).toHaveCount(june);
  await expect(page.getByRole('button', { name: 'Next 50' })).toHaveCount(0);
  await page.getByLabel('Account', { exact: true }).fill('61');
  await expect(lines(page)).toHaveCount(4);
  expect((await lines(page).allTextContents()).every((t) => /^\d\d\/06\/2025[A-Z]+-\d{4}61\d*/.test(t))).toBe(true);
  await page.getByLabel('Text', { exact: true }).fill('logistique');
  await expect(lines(page)).toHaveCount(1);
  await page.getByLabel('Text', { exact: true }).fill('no such thing');
  await expect(page.getByText('No lines match these filters.')).toBeVisible();
  await page.getByRole('button', { name: 'Clear filters' }).click();
  await expect(lines(page)).toHaveCount(june);

  await test.step('G3.1 a date is typed day first, whatever the browser\'s language; one no calendar has shows no line', async () => {
    const from = page.getByLabel('From', { exact: true });
    await from.fill('');
    await from.pressSequentially('12/06/2025');
    const since = Number(psql(db, "SELECT count(*) FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id WHERE e.entry_date BETWEEN '2025-06-12' AND '2025-06-30'"));
    await expect(lines(page)).toHaveCount(since);
    await from.fill('31/06/2025');
    await expect(page.getByText('One of the filters is not a date or an amount.')).toBeVisible();
    await expect(lines(page)).toHaveCount(0);
    await page.getByRole('button', { name: 'Clear filters' }).click();
    await expect(lines(page)).toHaveCount(june);
  });

  await lines(page).filter({ hasText: 'ACH-0015' }).first().click();
  await expect(panel(page).locator('.sel-meta')).toContainText('ACH-0015');
  await panel(page).getByRole('button', { name: 'Reverse', exact: true }).click();
  await panel(page).getByRole('button', { name: 'Reverse', exact: true }).click();
  await expect(panel(page).locator('.reversed-by')).toHaveText('reversal waiting');
  expect(psql(db, "SELECT status FROM core.draft_entry WHERE label = 'Reversal of ACH-0015'")).toBe('submitted');
  // back to the month: the same books, the reversal draft on today
  await page.getByRole('group', { name: 'View' }).getByRole('button', { name: 'Month', exact: true }).click();
  await expect(page.getByRole('button', { name: / Atlas Logistique Reversal of ACH-0015 2 880,00$/ })).toBeVisible();
});

test('F3-16 on untouched filters Next 50 shows the next page and stays there; First page goes back', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f3_16');
  // 30 entries of 2 lines more in June, for a second page: only the reading is tested, so the triggers are off
  psql(db, `SET session_replication_role = replica;
    INSERT INTO core.entry (fiscal_year_id, journal_code, number, entry_date, label, piece_ref, draft_id, created_by, validated_by, validated_at)
    SELECT x.fiscal_year_id, 'OD', 9000 + n, '2025-06-28', 'More ' || n, 'M-' || n, gen_random_uuid(), x.created_by, x.validated_by, x.validated_at
      FROM core.entry x, generate_series(1, 30) n WHERE x.ref = 'ACH-0015';
    INSERT INTO core.entry_line (entry_id, line_no, account_no, debit, credit)
    SELECT e.id, v.n, v.a, v.d, v.c FROM core.entry e, (VALUES (1, '6131', 100, 0), (2, '5141', 0, 100)) v(n, a, d, c) WHERE e.label LIKE 'More %';`);
  const june = Number(psql(db, "SELECT count(*) FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id WHERE e.entry_date BETWEEN '2025-06-01' AND '2025-06-30'"));
  await openAs(page, db, AYA);
  await page.getByRole('group', { name: 'View' }).getByRole('button', { name: 'List', exact: true }).click();
  await expect(lines(page)).toHaveCount(50);
  await page.getByRole('button', { name: 'Next 50' }).click();
  await expect(lines(page)).toHaveCount(june - 50);
  // a line picked there, and longer than the filters wait
  await lines(page).filter({ hasText: 'ACH-0015' }).first().click();
  await expect(panel(page).locator('.sel-meta')).toContainText('ACH-0015');
  await page.waitForTimeout(1000);
  await expect(lines(page)).toHaveCount(june - 50);
  await expect(panel(page).locator('.sel-meta')).toContainText('ACH-0015');
  await expect(lines(page).filter({ hasText: 'ACH-0015' }).first()).toHaveAttribute('aria-pressed', 'true');
  // the month and back: the same filters, the same page
  await page.getByRole('group', { name: 'View' }).getByRole('button', { name: 'Month', exact: true }).click();
  await page.getByRole('group', { name: 'View' }).getByRole('button', { name: 'List', exact: true }).click();
  await expect(lines(page)).toHaveCount(june - 50);
  await page.getByRole('button', { name: 'First page' }).click();
  await expect(lines(page)).toHaveCount(50);
});

test('F3-18 the account of a line opens its T, by mouse and by keyboard; a movement opens its entry; from the List too', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f3_18');
  await openAs(page, db, OMAR);
  await page.getByRole('button', { name: 'T 10', exact: true }).click();
  await page.getByRole('button', { name: /^ACH-0014 .* 3 840,00$/ }).click();
  await panel(page).getByRole('button', { name: '4411 Fournisseurs', exact: true }).click();
  const t = panel(page).getByRole('article', { name: 'Account 4411' });
  await expect(t.getByRole('heading')).toHaveText('4411 Fournisseurs');
  await expect(t.getByRole('group', { name: 'Debit' }).getByRole('button')).toHaveText(['16 BQ-0026 2 220,00', '26 BQ-0029 3 840,00']);
  await expect(t.getByRole('group', { name: 'Credit' }).getByRole('button')).toHaveText(['03 ACH-0013 2 220,00', '10 ACH-0014 3 840,00', '19 ACH-0015 2 880,00']);
  await expect(t.locator('.t-open')).toHaveText('opening3 840,00');
  await expect(t.locator('.t-close')).toHaveText('Closing 6 720,00 credit');
  // the same figures as the books' own trial balance (C13.7)
  expect(psql(db, "SELECT closing FROM core.trial_balance('2025-06-01', '2025-06-30') WHERE account_no = '4411'")).toBe('-6720.00');

  await test.step('by keyboard: Back holds the focus, then the account\'s line; a movement opens its entry and its day', async () => {
    await expect(t.getByRole('button', { name: 'Back to ACH-0014', exact: true })).toBeFocused();
    await page.keyboard.press('Enter');
    await expect(panel(page).getByRole('button', { name: '4411 Fournisseurs', exact: true })).toBeFocused();
    await page.keyboard.press('Enter');
    await t.getByRole('button', { name: /BQ-0029/ }).press('Enter');
    await expect(panel(page).locator('.sel-meta')).toContainText('BQ-0029');
    await expect(page.locator('.strip-day[aria-pressed="true"] .strip-d')).toHaveText('26');
  });

  await test.step('from the List, over the month of the entry, not of today', async () => {
    await page.getByRole('group', { name: 'View' }).getByRole('button', { name: 'List', exact: true }).click();
    await page.getByLabel('From', { exact: true }).fill('01/05/2025');
    await page.getByLabel('To', { exact: true }).fill('31/05/2025');
    await expect(lines(page).first()).toContainText('/05/2025');
    await page.getByLabel('Account', { exact: true }).fill('5141');
    await expect(lines(page).first()).toContainText('5141');
    await lines(page).first().click();
    await panel(page).getByRole('button', { name: /^5141 / }).click();
    const b = panel(page).getByRole('article', { name: 'Account 5141' });
    await expect(b.locator('.sel-meta')).toHaveText('01/05/202531/05/2025');
    const closing = psql(db, "SELECT closing FROM core.trial_balance('2025-05-01', '2025-05-31') WHERE account_no = '5141'");
    expect((await b.locator('.t-close b').textContent())?.replace(/[^\d,]/g, '')).toBe(closing.replace('-', '').replace('.', ','));
    // a movement of another entry than the one it was opened from
    const other = b.locator('button.t-item').first();
    const [ref = '', day = ''] = [(/[A-Z]+-\d+/.exec(await other.innerText()) ?? [])[0], (/^\d\d/.exec(await other.innerText()) ?? [])[0]];
    expect(ref).not.toBe((await b.getByRole('button', { name: /^Back to / }).innerText()).trim());
    await other.click();
    await expect(panel(page).locator('.sel-meta')).toContainText(`${ref}${day}/05/2025`);
  });
});

test('F3-5 an Auditor\'s session has no write action available, and the API refuses each one', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f3_5');
  await openAs(page, db, OMAR);
  const writes = /^(Validate|Validate all.*|Send back|Reverse)$/;
  await expect(page.getByRole('button', { name: writes })).toHaveCount(0);
  await page.getByRole('button', { name: 'T 19', exact: true }).click();
  await page.getByRole('button', { name: 'ACH-0015 Atlas Logistique Purchase Atlas Logistique 2 880,00', exact: true }).click();
  await expect(panel(page).locator('.sel-meta')).toContainText('ACH-0015');
  await expect(page.getByRole('button', { name: writes })).toHaveCount(0);
  await page.getByRole('group', { name: 'View' }).getByRole('button', { name: 'List', exact: true }).click();
  await lines(page).filter({ hasText: 'ACH-0015' }).first().click();
  await expect(panel(page).locator('.sel-meta')).toContainText('ACH-0015');
  await expect(page.getByRole('button', { name: writes })).toHaveCount(0);
  // F3.13: and the database refuses each write from the auditor
  const draft = psql(db, "SELECT id || ' ' || version FROM core.draft_entry WHERE piece_ref = 'INV-000019'").split(' ');
  const entry = psql(db, "SELECT id FROM core.entry WHERE ref = 'ACH-0015'");
  for (const [fn, args] of [
    ['draft_approve', { id: draft[0], version: draft[1] }],
    ['draft_reject', { id: draft[0], version: draft[1], reason: 'Not the auditor\'s to say' }],
    ['entry_reverse', { entry_id: entry }],
    ['draft_submit', { id: draft[0] }],
  ] as const) {
    const r = callAs(db, OMAR, 'core', fn, args);
    expect([fn, r.status]).toEqual([fn, 403]);
  }
  expect(status(db, 'INV-000019')).toBe('submitted');
});

const period = (page: Page) => page.locator('.header .period');

test('F3-31 the month button: another month in the Journal and back, and from Bank to a month of the Journal', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f3_31');
  await openJournal(page, db);
  await period(page).click();
  await expect(page.getByRole('menuitemradio')).toHaveText(['June 2025', 'May 2025', 'April 2025', 'March 2025', 'February 2025', 'January 2025']);
  await expect(page.getByRole('menuitemradio', { checked: true })).toBeFocused();
  await page.keyboard.press('ArrowDown');
  await page.keyboard.press('Enter');
  await expect(period(page)).toHaveText('May 2025');
  await expect(page.getByRole('region', { name: 'May 2025' })).toBeVisible();
  const may = psql(db, "SELECT count(*) FROM core.entry WHERE entry_date BETWEEN '2025-05-01' AND '2025-05-31'");
  await expect(page.locator('.header')).toContainText(`${may} entries`);
  // the books' day is in no other month
  await expect(page.locator('.strip-day.today')).toHaveCount(0);
  // the live drafts of June stand after May (F3.23)
  await expect(page.getByTitle('June 2025, 3 drafts')).toBeVisible();
  await page.getByRole('button', { name: 'List', exact: true }).click();
  await expect(page.getByLabel('From', { exact: true })).toHaveValue('01/05/2025');
  await period(page).click();
  await page.getByRole('menuitemradio', { name: 'June 2025' }).click();
  await page.getByRole('button', { name: 'Month', exact: true }).click();
  await expect(page.locator('.header')).toContainText('3 drafts');

  await page.getByRole('link', { name: 'Bank' }).click();
  await expect(page.getByRole('heading', { name: 'Bank', level: 1 })).toBeVisible();
  await period(page).click();
  await expect(page.getByRole('menu')).toContainText('Open in the Journal');
  await page.getByRole('menuitem', { name: 'April 2025' }).click();
  await expect(page.getByRole('heading', { name: 'Journal', level: 1 })).toBeVisible();
  await expect(period(page)).toHaveText('April 2025');
});

test('F3-32 an entry opens its seal, its invoice and its document in the panel; its history, for the auditor alone', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f3_32');
  await openJournal(page, db);
  const [id, ref, hash] = psql(db, `SELECT e.id || ' ' || e.ref || ' ' || encode(s.hash, 'hex') FROM core.entry e JOIN core.entry_seal s ON s.entry_id = e.id
    WHERE e.entry_date >= '2025-06-01' AND e.meta #>> '{inv,invoice_id}' IS NOT NULL ORDER BY e.id LIMIT 1`).split(' ') as [string, string, string];
  psql(db, `SET session_replication_role = replica; UPDATE core.entry SET document_id = (SELECT id FROM core.document ORDER BY created_at LIMIT 1) WHERE id = ${id}`);
  await page.reload();
  const open = async () => {
    await page.locator('.strip-day').nth(Number(psql(db, `SELECT extract(day FROM entry_date) FROM core.entry WHERE id = ${id}`)) - 1).click();
    await page.getByRole('button', { name: new RegExp(`^${ref} `) }).click();
  };
  await open();
  await panel(page).getByTitle('Seal and history').click();
  const story = page.getByRole('article', { name: `Seal and history of ${ref}` });
  await expect(story.getByTitle(hash)).toBeVisible();
  await expect(story).toContainText('WrittenAya');
  await expect(story).toContainText('StampedIlyas');
  await expect(story.getByRole('heading', { name: 'History' })).toHaveCount(0);
  await story.getByRole('button', { name: `Back to ${ref}` }).click();
  await panel(page).getByTitle('See the document').click();
  await expect(page.getByRole('article', { name: `Document of ${ref}` }).getByRole('img')).toBeVisible();
  await page.getByRole('button', { name: `Back to ${ref}` }).click();
  await panel(page).getByTitle('Seal and history').click();
  await page.getByRole('link', { name: 'Open its invoice' }).click();
  await expect(page.getByRole('heading', { name: 'Invoices', level: 1 })).toBeVisible();

  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  await serveBooks(page, db, ...OMAR);
  await page.goto('/journal');
  await open();
  await panel(page).getByTitle('Seal and history').click();
  await expect(story.getByRole('heading', { name: 'History' })).toBeVisible();
  await expect(story.getByRole('listitem').last()).toContainText('Entry validate');
});
