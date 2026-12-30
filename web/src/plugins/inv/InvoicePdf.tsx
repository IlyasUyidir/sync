import { Page, StyleSheet, Text, View, pdf } from '@react-pdf/renderer';
import type { Stamp } from '../../core/export/doc';
import { Foot, s, Sheet } from '../../core/export/TablePdf';
import { formatAmount, formatDate, type Amount, type IsoDate } from '../../core/format';
import { sayDb, tr } from '../../core/lang';

type Seller = { name: string; legal_form: string | null; address: string | null; city: string | null; ice: string | null; if_number: string | null; rc_number: string | null; tp_number: string | null;
  capital: Amount | null; phone: string | null; email: string | null };
/** F4.88: inv.invoice_file(). */
export type InvoiceFile = {
  kind: 'sale' | 'sale_credit'; number: string; date: IsoDate; due: IsoDate; days: number; notes: string | null; reversed: boolean; credits: { number: string; date: IsoDate } | null;
  seller: Seller; customer: { name: string; is_professional: boolean; address: string | null; city: string | null; ice: string | null; if_number: string | null };
  items: { description: string; quantity: string; unit_price: Amount; discount_pct: string; tva_code: string; ht: Amount }[];
  taxes: { code: string; label: string; rate: string; base: Amount; amount: Amount }[]; ht: Amount; tva: Amount; ttc: Amount;
};

const p = StyleSheet.create({
  top: { flexDirection: 'row', justifyContent: 'space-between', gap: 24 },
  seller: { fontSize: 13, fontWeight: 600 },
  soft: { fontSize: 8.5, color: '#55534E', marginTop: 3 },
  number: { fontSize: 18, fontWeight: 600, textAlign: 'right' },
  end: { textAlign: 'right' },
  who: { flexDirection: 'row', justifyContent: 'space-between', gap: 24, marginTop: 26, marginBottom: 18 },
  label: { color: '#55534E', fontSize: 8 },
  strong: { fontSize: 11, fontWeight: 600, marginTop: 2 },
  sums: { marginTop: 14, marginLeft: 'auto', width: 260 },
  sum: { flexDirection: 'row', justifyContent: 'space-between', paddingVertical: 3 },
  big: { fontSize: 13, fontWeight: 600, borderTopWidth: 1.2, borderColor: '#18181B', marginTop: 4, paddingTop: 6 },
  law: { fontSize: 8.5, marginTop: 24, color: '#55534E' },
  copy: { fontSize: 11, fontWeight: 600, color: '#B33A0B', textAlign: 'right', marginTop: 2 },
});

const place = (x: { address: string | null; city: string | null }) => [x.address, x.city].filter((v) => v).join(', ');
const comma = (n: string) => n.replace('.', ',');
const W = { what: 4, few: 1.1, some: 1.5 };
const grow = (n: number) => ({ flexGrow: n, flexShrink: 1, flexBasis: 0 });

/** F11.8, F11.9: every mention article 145 of the CGI asks for; "Copy" from the second export on. */
export async function invoicePdf(f: InvoiceFile, stamp: Stamp): Promise<Blob> {
  const credit = f.kind === 'sale_credit';
  const cut = f.items.some((i) => i.discount_pct !== '0');
  const title = `${credit ? tr('Credit note') : tr('Invoice')} ${f.number}`;
  const ids = [['ICE', f.seller.ice], ['IF', f.seller.if_number], ['RC', f.seller.rc_number?.replace(/^RC\s*/i, '')], ['TP', f.seller.tp_number]].filter(([, v]) => v);
  const rate = new Map(f.taxes.map((t) => [t.code, `${comma(t.rate)} %`]));
  return pdf(
    <Sheet title={title} stamp={stamp} company={f.seller.name}>
      <Page size="A4" style={s.page}>
        <View style={p.top}>
          <View style={grow(1)}>
            <Text style={p.seller}>{f.seller.name}</Text>
            <Text style={p.soft}>{[f.seller.legal_form, f.seller.capital === null ? null : tr`capital ${formatAmount(f.seller.capital)} DH`].filter((v) => v).join(', ')}</Text>
            <Text style={p.soft}>{place(f.seller)}</Text>
            <Text style={p.soft}>{ids.map(([k, v]) => `${k ?? ''} ${v ?? ''}`).join('   ')}</Text>
          </View>
          <View>
            <Text style={p.number}>{title}</Text>
            <Text style={[p.soft, p.end]}>{formatDate(f.date)}</Text>
            {f.credits ? <Text style={[p.soft, p.end]}>{tr`Credits invoice ${f.credits.number} of ${formatDate(f.credits.date)}`}</Text> : null}
            {stamp.copy_no > 1 ? <Text style={p.copy}>{tr('Copy')}</Text> : null}
            {f.reversed ? <Text style={p.copy}>{tr('Cancelled')}</Text> : null}
          </View>
        </View>
        <View style={p.who}>
          <View style={grow(1)}>
            <Text style={p.label}>{tr('Customer')}</Text>
            <Text style={p.strong}>{f.customer.name}</Text>
            <Text style={p.soft}>{place(f.customer)}</Text>
            {/* F4-22: an individual has none */}
            {f.customer.is_professional && f.customer.ice ? <Text style={p.soft}>{tr`ICE ${f.customer.ice}`}</Text> : null}
          </View>
          {credit ? null : (
            <View>
              <Text style={[p.label, p.end]}>{tr('Due')}</Text>
              <Text style={[p.strong, p.end]}>{formatDate(f.due)}</Text>
              <Text style={[p.soft, p.end]}>{f.days === 0 ? tr('Payment on receipt') : tr`Payment within ${f.days} days`}</Text>
            </View>
          )}
        </View>
        <View style={s.head} fixed>
          <Text style={[s.cell, grow(W.what)]}>{tr('What')}</Text><Text style={[s.cell, s.right, grow(W.few)]}>{tr('Quantity')}</Text><Text style={[s.cell, s.right, grow(W.some)]}>{tr('Unit price HT')}</Text>
          {cut ? <Text style={[s.cell, s.right, grow(W.few)]}>{tr('Discount')}</Text> : null}<Text style={[s.cell, s.right, grow(W.few)]}>TVA</Text><Text style={[s.cell, s.right, grow(W.some)]}>{tr('Amount HT')}</Text>
        </View>
        {f.items.map((i, n) => (
          <View key={n} style={s.row} wrap={false}>
            <Text style={[s.cell, grow(W.what)]}>{i.description}</Text><Text style={[s.cell, s.right, grow(W.few)]}>{comma(i.quantity)}</Text><Text style={[s.cell, s.right, grow(W.some)]}>{formatAmount(i.unit_price)}</Text>
            {cut ? <Text style={[s.cell, s.right, grow(W.few)]}>{i.discount_pct === '0' ? '' : `${comma(i.discount_pct)} %`}</Text> : null}
            <Text style={[s.cell, s.right, grow(W.few)]}>{rate.get(i.tva_code) ?? ''}</Text><Text style={[s.cell, s.right, grow(W.some)]}>{formatAmount(i.ht)}</Text>
          </View>
        ))}
        <View style={p.sums} wrap={false}>
          <View style={p.sum}><Text>Total HT</Text><Text>{formatAmount(f.ht)}</Text></View>
          {f.taxes.map((t) => <View key={t.code} style={p.sum}><Text>{tr`${sayDb(t.label)}, on ${formatAmount(t.base)}`}</Text><Text>{formatAmount(t.amount)}</Text></View>)}
          <View style={[p.sum, p.big]}><Text>Total TTC</Text><Text>{tr`${formatAmount(f.ttc)} DH`}</Text></View>
        </View>
        {f.notes ? <Text style={p.law}>{f.notes}</Text> : null}
        <Text style={p.law}>{[f.seller.phone, f.seller.email].filter((v) => v).join('   ')}</Text>
        <Foot stamp={stamp} />
      </Page>
    </Sheet> as Parameters<typeof pdf>[0]).toBlob();
}
