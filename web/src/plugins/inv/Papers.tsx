import { rpc } from '../../core/api/client';
import { useRpc } from '../../core/api/useRpc';
import { ExportButtons } from '../../core/export/ExportButtons';
import type { FileOf } from '../../core/export/exportFile';
import type { InvoiceFile } from './InvoicePdf';
import { tr } from '../../core/lang';

/** F4.89, F11.18: a sale and its credit notes as PDF, each once it has its number. */
export function Papers({ id }: { id: string }) {
  const papers = useRpc<{ id: string; number: string; credit: boolean }[]>('inv', 'papers', { invoice_id: id });
  if (!papers?.length) return null;
  const files = papers.map((x): FileOf => ({
    label: `${x.credit ? tr('Credit note') : tr('Invoice')} ${x.number}`, kind: 'invoice', params: { invoice_id: x.id }, exts: ['pdf'], of: x.number,
    build: async (stamp) => {
      const f = await rpc<InvoiceFile>('inv', 'invoice_file', { invoice_id: x.id });
      return (await import('./InvoicePdf')).invoicePdf(f, stamp);
    },
  }));
  return <ExportButtons files={files} />;
}
