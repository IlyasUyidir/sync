// @vitest-environment node
import { renderToStaticMarkup } from 'react-dom/server';
import { MemoryRouter } from 'react-router';
import { describe, expect, test } from 'vitest';
import { parseJson } from '../../core/api/client';
import type { IsoDate } from '../../core/format';
import type { Session } from '../../core/session/session';
import { cashPath, headline, SoFar, tasks, type Board } from './HomeScreen';

const today = '2025-06-29' as IsoDate;
const ilyas: Session = { userId: 'u1', fullName: 'Ilyas Bouazza', role: 'finance_manager', today, demo: true };
const aya: Session = { userId: 'u2', fullName: 'Aya Baha', role: 'accountant', today, demo: true };

/** A board as the API client reads it: amounts keep the text the database wrote. */
function board(over: Record<string, unknown> = {}): Board {
  const b = {
    as_of: today,
    drafts: { count: 0, total: 0.00, makers: [], in_period: 0, rows: [] },
    bank: { statement: 0.00, ledger: 0.00, gap: 0.00, open: 0, rows: [] },
    inbox: { count: 0, rows: [] },
    late: { count: 0, total: 0.00, customers: 0, max_days: null, rows: [] },
    close: { starts_on: '2025-06-01', drafts: true, bank: true, tva: true, checklist: true, done: 4 },
    tva: null,
    latest: [],
    ...over,
  };
  return parseJson(JSON.stringify(b).replace(/"(statement|ledger|gap|total)":0(?=[,}])/g, '"$1":0.00')) as Board;
}

const bankRows = [
  { account_no: '5141', side: 'statement', date: '2025-06-24', label: 'PRLV', amount: -430.20 },
  { account_no: '5141', side: 'ledger', date: '2025-06-26', label: 'Cheque', amount: -430.20 },
];

describe('Home', () => {
  test('F9.1 F9.19 the month words follow the board\'s day, not the day the session began', () => {
    // signed in on 29/06; the books' day is now 01/07: July's close, July's drafts
    const rows = [{ draft_id: 'd1', status: 'submitted', piece_ref: null, label: 'Printing', amount: 1704.00, document: true,
      invoice_id: null, maker_name: 'Aya Baha' }];
    const b = board({ as_of: '2025-07-01', drafts: { count: 1, total: 1704.00, makers: ['Aya Baha'], in_period: 1, rows },
      close: { starts_on: '2025-07-01', drafts: false, bank: true, tva: true, checklist: true, done: 3 } });
    expect(tasks(b, ilyas).find((t) => t.kind === 'drafts')?.status).toBe('Blocks July');
    const html = renderToStaticMarkup(<MemoryRouter><SoFar b={b} cash={null} weeks={[]} /></MemoryRouter>);
    expect(html).toContain('aria-label="July so far"');
    expect(html).toContain('Closing July');
    expect(html).not.toContain('June');
  });

  test('C10.2 the headline never says the month holding today can close', () => {
    // the caller has nothing to validate and the bank agrees, but someone's draft is still dated in June
    const inbox = { count: 1, rows: [{ document_id: 'x', filename: 'a.pdf', received_at: '2025-06-29T10:00:00Z',
      received_by_name: 'Aya Baha' }] };
    const b = board({ inbox, drafts: { count: 0, total: 0.00, makers: [], in_period: 1, rows: [] } });
    const open = tasks(b, ilyas).filter((t) => t.open);
    expect(headline(open)).toBe('1 thing out of sync');
    expect(headline([])).toBe('Everything is in sync');
  });

  test('R.6 only a finance manager is offered to validate the drafts', () => {
    const rows = [{ draft_id: 'd1', status: 'submitted', piece_ref: null, label: 'Printing', amount: 1704.00, document: false,
      invoice_id: null, maker_name: 'Aya Baha' }];
    const b = board({ drafts: { count: 1, total: 1704.00, makers: ['Aya Baha'], in_period: 1, rows } });
    expect(tasks(b, aya).find((t) => t.kind === 'drafts')?.act).toBeNull();
    expect(tasks(b, ilyas).find((t) => t.kind === 'drafts')?.act).toBe('Validate 1');
  });

  test('F9.23 F4.71 an accountant and a finance manager are offered to remind; late customers all reminded today are in sync', () => {
    const rows = [{ invoice_id: 'i1', number: 'FAC-1', party_id: 'p1', party_name: 'Souk', days_late: 3, amount: 100.00, reminded: false },
      { invoice_id: 'i2', number: 'FAC-2', party_id: 'p2', party_name: 'Medina', days_late: 2, amount: 100.00, reminded: true }];
    const some = board({ late: { count: 2, total: 200.00, customers: 2, reminded: 1, max_days: 3, rows } });
    expect(tasks(some, aya).find((t) => t.kind === 'late')?.act).toBe('Remind 1');
    expect(tasks(some, ilyas).find((t) => t.kind === 'late')?.act).toBe('Remind 1');
    expect(tasks(some, ilyas).find((t) => t.kind === 'late')?.open).toBe(true);
    const all = board({ late: { count: 2, total: 200.00, customers: 2, reminded: 2, max_days: 3,
      rows: rows.map((r) => ({ ...r, reminded: true })) } });
    expect(tasks(all, ilyas).find((t) => t.kind === 'late')?.open).toBe(false);
  });

  test('F5.27 an open bank task blocks only when the close step says so; equal balances show =', () => {
    const open = { statement: 1.00, ledger: 1.00, gap: 0.00, open: 2, rows: bankRows };
    const free = tasks(board({ bank: open }), ilyas).find((t) => t.kind === 'bank');
    expect([free?.open, free?.status, free?.tone, free?.same]).toEqual([true, 'Ready', 'violet', true]);
    const blocked = board({ bank: { ...open, gap: 15120.00, statement: 15121.00 },
      close: { starts_on: '2025-06-01', drafts: true, bank: false, tva: true, checklist: true, done: 3 } });
    const bank = tasks(blocked, ilyas).find((t) => t.kind === 'bank');
    expect([bank?.status, bank?.tone, bank?.same]).toEqual(['Blocks June', 'orange', false]);
  });

  test('F9.11 F9.19 no period and no fiscal year: no count of steps, no cash line, no error', () => {
    const html = renderToStaticMarkup(
      <MemoryRouter>
        <SoFar b={board({ close: null })} cash={null}
          weeks={[{ last_day: '2025-07-05' as IsoDate, ending_cash: null, negative: false }]} />
      </MemoryRouter>,
    );
    expect(html).toContain('<span>Closing June</span><span>—</span>');
    expect(html).not.toContain('0/4');
    expect(html).not.toContain('blocks');
    expect(html).not.toContain('<svg viewBox="0 0 220 54"');
  });

  test('P8.3 a whole amount of 0,00 is an amount: the cash line still draws', () => {
    const zero = (parseJson('{"a": 0}') as { a: IsoDate }).a as unknown as Parameters<typeof cashPath>[0];
    const html = renderToStaticMarkup(
      <MemoryRouter>
        <SoFar b={board()} cash={zero} weeks={[{ last_day: '2025-07-05' as IsoDate, ending_cash: zero, negative: false }]} />
      </MemoryRouter>,
    );
    expect(html).toContain('aria-label="Cash goes from 0,00 today to 0,00 by 05/07/2025"');
  });

  test('G1.2 the cash line is scaled in whole cents, rounded half up', () => {
    const a = (s: string) => parseJson(s) as Parameters<typeof cashPath>[0];
    const chart = cashPath(a('115352.60'), ['115352.61', '115352.62', '115352.63', '115352.64'].map(a));
    expect(chart.d).toBe('M2 42 H56 V35 H110 V27 H164 V20 H218 V12');
    const june = cashPath(a('115352.60'), ['126752.60', '124232.60', '122912.60', '130112.60'].map(a));
    expect(june.d).toBe('M2 42 H56 V19 H110 V24 H164 V27 H218 V12');
  });

  test('F9.4 a week ending below 0 is orange and said in words; the projection is labelled as not official', () => {
    // F9-2's fixture on 24/06/2025: 100,00 today, weeks ending 0,00, −80,00, −30,00, 50,00
    const a = (s: string) => parseJson(s) as Parameters<typeof cashPath>[0];
    const ends = ['0.00', '-80.00', '-30.00', '50.00'];
    const weeks = ends.map((e, i) => ({ last_day: `2025-07-0${i + 1}` as IsoDate, ending_cash: a(e), negative: e.startsWith('-') }));
    const html = renderToStaticMarkup(
      <MemoryRouter><SoFar b={board()} cash={a('100.00')} weeks={weeks} /></MemoryRouter>,
    );
    expect(html.match(/<circle class="negative"/g)).toHaveLength(2);
    expect(html).toContain('<div class="tile-note negative">Below 0 in weeks 2, 3</div>');
    expect(html).toContain('<div class="tile-note">Projection from due dates — not official</div>');
    expect(html).toContain('<span>→ 50,00</span>');
    const last = renderToStaticMarkup(
      <MemoryRouter><SoFar b={board()} cash={a('100.00')}
        weeks={[{ last_day: '2025-07-01' as IsoDate, ending_cash: a('-1.00'), negative: true }]} /></MemoryRouter>,
    );
    expect(last).toContain('<span class="negative">→ −1,00</span>');
    expect(last).toContain('Below 0 in week 1');
  });

  test('F9.12 the next TVA deadline is orange, with a word, when its alert is set', () => {
    const tva = (alert: boolean, days: number) => ({ period_from: '2025-05-01', period_to: '2025-05-31', deadline: '2025-06-30',
      days_left: days, alert, return_id: null, collected: null, deductible: null, due: null });
    const html = (alert: boolean, days: number) => renderToStaticMarkup(
      <MemoryRouter><SoFar b={board({ tva: tva(alert, days) })} cash={null} weeks={[]} /></MemoryRouter>,
    );
    expect(html(true, 6)).toContain('<span>TVA return</span><span class="tile-alert">Due soon</span><span>6 days</span>');
    expect(html(true, -2)).toContain('<span class="tile-alert">Late</span>');
    expect(html(false, 8)).not.toContain('tile-alert');
  });
});
