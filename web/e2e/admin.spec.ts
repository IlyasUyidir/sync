// F1.17 to F1.22: Users, Security, Audit, Integrity and Technical logs against the real database functions.
import { readFileSync } from 'node:fs';
import { expect, test, type Page } from '@playwright/test';
import excel from 'exceljs';
import { callAs, freshCopy, psql, serveBooks, type Api } from './support/books';

const ADMIN = ['admin@sync-demo.ma', 'Admin-demo-2025'] as const;
const OMAR = ['omar@sync-demo.ma', 'Omar-demo-2025'] as const;

async function open(page: Page, db: string, who: readonly [string, string], at: string): Promise<Api> {
  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  const api = await serveBooks(page, db, ...who);
  await page.goto(at);
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  return api;
}
const button = (page: Page, name: string | RegExp) => page.getByRole('button', { name, exact: true });
const field = (page: Page, name: string) => page.getByLabel(name, { exact: true });

test('F1-13 a user is made, given another role, signed out, given a password, deactivated, each with its reason', async ({ page }) => {
  test.setTimeout(120_000);
  const db = freshCopy('sync_june_0', 'f1_13');
  // C1.20: a checkpoint made over half an hour ago holds idle sessions; the ones of this test are in use
  psql(db, 'UPDATE core.session SET last_refresh_at = now()');
  await open(page, db, ADMIN, '/users');
  await button(page, 'New user').click();
  await field(page, 'Name').fill('Salma Idrissi');
  await field(page, 'Email').fill('aya@sync-demo.ma');
  await button(page, 'Create user').click();
  await expect(page.getByRole('alert')).toContainText('Already exists');
  await field(page, 'Email').fill('salma@sync-demo.ma');
  const password = await field(page, 'Temporary password').inputValue();
  expect(password).toMatch(/^\w{4}(-\w{4}){3}$/);
  await button(page, 'Create user').click();
  await expect(page.getByRole('row', { name: /Salma Idrissi/ })).toContainText('has a temporary password');
  // the password works, and opens nothing before it is changed (C1.41)
  expect(callAs(db, ['salma@sync-demo.ma', password], 'core', 'whoami', {}).body).toContain('SYNC-AUTH-05');

  await button(page, 'Aya Baha').click();
  await button(page, 'Change role').click();
  await field(page, 'New role').selectOption('Auditor');
  await expect(button(page, 'Change role')).toBeDisabled();
  await field(page, 'Reason').fill('Moves to control');
  await button(page, 'Change role').click();
  await expect(page.getByRole('row', { name: /Aya Baha/ })).toContainText('Auditor');
  await expect(page.getByText('Signed in nowhere.')).toBeVisible();
  await button(page, 'Deactivate').click();
  await field(page, 'Reason').fill('Left the company');
  await button(page, 'Deactivate').click();
  await expect(page.getByRole('row', { name: /Aya Baha/ })).toContainText('Deactivated');
  await button(page, 'Omar Tazi').click();
  await button(page, /^End the session/).click();
  await expect(page.getByText('Signed in nowhere.')).toBeVisible();
  await button(page, 'Sync Admin').click();
  await expect(page.getByText('This is you: another administrator changes your role.')).toBeVisible();
  expect(psql(db, `SELECT string_agg(action || ':' || coalesce(reason, ''), ' ' ORDER BY id) FROM core.audit_log WHERE action IN ('user_set_role', 'user_set_active', 'session_revoke') AND category IN ('admin', 'security')`)).toBe('user_set_role:Moves to control user_set_active:Left the company session_revoke:');
});

test('F1-14 the security log, its filters, its file, and the technical logs, with no call to the books', async ({ page }) => {
  test.setTimeout(120_000);
  const db = freshCopy('sync_june_0', 'f1_14');
  psql(db, `INSERT INTO ops.tech_log (at, source, level, message, http_method, http_path, http_status) VALUES (now(), 'caddy', 'error', 'upstream gone', 'POST', '/api/rpc/x', 502);
    INSERT INTO ops.job_run (job, status, finished_at) VALUES ('backup', 'failed', now())`);
  const api = await open(page, db, ADMIN, '/security');
  const rows = page.locator('tbody tr');
  await page.getByLabel('Suspicious only').check();
  await expect(rows).toHaveCount(Number(psql(db, 'SELECT count(*) FROM core.v_security_log WHERE suspicious')));
  await field(page, 'Email').fill('nobody');
  await expect(page.getByText('Nothing matches.')).toBeVisible();
  await field(page, 'Email').fill('ILYAS');
  await expect(rows.first()).toContainText('Locked after wrong passwords');
  const coming = page.waitForEvent('download');
  await button(page, 'Export Excel').click();
  const got = await coming;
  expect(got.suggestedFilename()).toMatch(/^sync_security_log_all_\d+\.xlsx$/);
  const book = new excel.Workbook();
  await book.xlsx.load(readFileSync(await got.path()) as unknown as Parameters<typeof book.xlsx.load>[0]);
  expect(book.getWorksheet('Security log')?.lastRow?.getCell(3).value).toBe('ilyas@sync-demo.ma');
  expect(book.getWorksheet('Stamp')?.getCell('A1').value).toBe('Export');

  await page.getByRole('link', { name: 'Technical logs' }).click();
  await expect(rows).toHaveCount(1);
  await expect(rows.first()).toContainText('POST /api/rpc/x 502');
  await expect(page.getByRole('region', { name: 'Backup' })).toContainText('It never worked yet.');
  // F1.23
  expect(api.requests.filter((r) => r.schema !== 'core' && r.schema !== 'home')).toEqual([]);
  expect(api.calls).not.toContain('company_card');
});

test('F1-5 F1-15 an audit row field by field, the way to what it is about, its extract, and a broken chain found', async ({ page }) => {
  test.setTimeout(120_000);
  const db = freshCopy('sync_june_0', 'f1_15');
  expect(callAs(db, ['aya@sync-demo.ma', 'Aya-demo-2025'], 'core', 'party_create', { party: { kind: 'supplier', name: 'Papeterie Nour', city: 'Rabat' } }).status).toBe(200);
  await open(page, db, OMAR, '/audit');
  await field(page, 'About').fill('party');
  await button(page, 'Party insert').first().click();
  const detail = page.locator('.pg-detail');
  await expect(detail.getByRole('row', { name: /^City/ })).toContainText('Rabat');
  await field(page, 'About').fill('');
  await field(page, 'Action').fill('entry validate');
  await button(page, 'Entry validate').first().click();
  const link = detail.getByRole('link', { name: /^Open .* in the Journal$/ });
  const ref = /^Open (\S+)/.exec(await link.innerText())?.[1] ?? '';
  const coming = page.waitForEvent('download');
  await button(page, 'Export PDF').click();
  expect((await coming).suggestedFilename()).toMatch(/^sync_audit_extract_all_\d+\.pdf$/);
  await link.click();
  await expect(page).toHaveURL(/\/journal$/);
  await expect(page.locator('main')).toContainText(ref);

  await page.getByRole('link', { name: 'Integrity' }).click();
  await button(page, 'Check integrity').click();
  await expect(page.getByText('The chains are intact')).toBeVisible();
  const bad = psql(db, `SET session_replication_role = replica; UPDATE core.entry_line SET label = 'changed' WHERE entry_id = 5; UPDATE core.audit_log SET reason = 'x' WHERE id = (SELECT max(id) - 5 FROM core.audit_log); SELECT ref FROM core.entry WHERE id = 5`);
  await button(page, 'Check integrity').click();
  await expect(page.getByText('A chain is broken')).toBeVisible();
  await expect(page.getByRole('row', { name: /^Entries/ }).getByRole('link')).toHaveText(bad.split('\n').at(-1) ?? '');
  await page.getByRole('row', { name: /^Audit log/ }).getByRole('link').click();
  await expect(button(page, /^Only row \d+: show every row$/)).toBeVisible();
  await expect(page.locator('tbody tr')).toHaveCount(1);
});
