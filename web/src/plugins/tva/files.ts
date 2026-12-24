import { rpc } from '../../core/api/client';
import type { Column, Doc } from '../../core/export/doc';
import type { FileOf } from '../../core/export/exportFile';
import { formatDate, type Amount, type IsoDate } from '../../core/format';
import { SECTIONS } from './names';
import type { Page } from './types';

type Money = Amount | number | null;
const m = (a: Money) => (a === null ? null : String(a));
type Releve = {
  supplier: string | null; if_number: string | null; ice: string | null; invoice_ref: string | null; invoice_date: IsoDate | null; description: string | null; ht: Money; tva: Money; rate: Money;
  payment_method: string | null; payment_ref: string | null; payment_date: IsoDate | null;
};
const text = (title: string, share: number): Column => ({ title, kind: 'text', share });
const amount = (title: string): Column => ({ title, kind: 'amount', share: 1.5 });
const date = (title: string): Column => ({ title, kind: 'date', share: 1.3 });
/** 0.2000 → 20 %, moved as text: the point goes two places right. */
export function percent(rate: Money): string {
  const [whole = '0', part = ''] = String(rate ?? '').split('.');
  const digits = `${whole}${part.padEnd(4, '0')}`;
  const at = digits.length - (part.padEnd(4, '0').length - 2);
  const left = digits.slice(0, at).replace(/^0+(?=\d)/, '');
  const right = digits.slice(at).replace(/0+$/, '');
  return `${left}${right ? `,${right}` : ''} %`;
}

/** F6.44, F6.45, F11.15: a return, its sections and the relevé des déductions; `off` says why it can't be made yet. */
export const notYet = (page: Page) => (page.validated ? null : 'Once the return is stamped');
export function returnFile(page: Page, name: string): FileOf[] {
  const { id } = page;
  return [{
    label: `TVA return, ${name}`, kind: 'tva_return', params: { date_from: page.period_from, date_to: page.period_to, return_id: id }, exts: ['pdf', 'xlsx'],
    read: async (): Promise<Doc> => {
      const rows = await rpc<Releve[]>('tva', 'releve_deductions', { id });
      const line = (label: string, a: Amount, total = false) => ({ cells: [label, m(a)], ...(total ? { tone: 'total' as const } : {}) });
      return {
        title: 'Déclaration de TVA', subtitle: `${formatDate(page.period_from)} to ${formatDate(page.period_to)}, ${page.regime === 'debits' ? 'régime des débits' : 'régime des encaissements'}`,
        notes: page.filed_on ? [`Filed on ${formatDate(page.filed_on)}, receipt ${page.receipt ?? ''}`] : [],
        tables: [
          { name: 'Figures', columns: [text('', 5), amount('Amount')], rows: [
            line('TVA collected', page.collected), line('Deductible, goods and services', page.deductible_goods), line('Deductible, assets', page.deductible_assets), line('Credit carried in', page.credit_in),
            line('TVA due', page.due, true), line('Credit carried out', page.new_credit)] },
          { name: 'Sections', columns: [text('Section', 3), text('Rate', 2.4), amount('Base HT'), amount('TVA'), amount('Not deductible')],
            rows: page.sections.map((s) => ({ cells: [SECTIONS[s.section] ?? s.section, s.label, m(s.base), m(s.tax), m(s.refused)] })) },
          { name: 'Relevé des déductions', columns: [text('Fournisseur', 2.4), text('IF', 1.3), text('ICE', 2.2), text('Facture', 1.6), date('Date'), text('Désignation', 2.6), amount('HT'), amount('TVA'), text('Taux', 0.9), text('Paiement', 1.4), text('Référence', 1.4), date('Payé le')],
            rows: rows.map((r) => ({ cells: [r.supplier, r.if_number, r.ice, r.invoice_ref, r.invoice_date, r.description, m(r.ht), m(r.tva), percent(r.rate), r.payment_method, r.payment_ref, r.payment_date] })) },
        ],
      };
    },
  }];
}
