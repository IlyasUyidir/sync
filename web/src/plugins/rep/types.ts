import type { Amount, IsoDate } from '../../core/format';

/** F7.29: a rubric, or the smallest of a column together (`rubrics`: how many). `change`: in whole percent since the month before. */
export type Block = { code: string; label: string; amount: Amount; change: number | null; rubrics: number | null; accounts: { account_no: string; label: string; amount: Amount }[] };
/** F7.28: rep.screen_view(). */
export type Page = {
  as_of: IsoDate; day: IsoDate | null; before: IsoDate; year: { id: number; label: string; starts_on: IsoDate; ends_on: IsoDate; status: string }; months: { day: IsoDate; starts_on: IsoDate }[];
  journals: { code: string; label: string; bank: string | null }[]; kept: Amount; kept_before: Amount | null; kept_change: number | null;
  drafts: number; pending: boolean; products: Amount; charges: Amount; result: Amount; result_abs: Amount; loss: boolean; cpc_total: Amount; result_change: number | null;
  assets: Amount; liabilities: Amount; even: boolean; gaps: { account_no: string; label: string }[]; blocks: Record<'produit' | 'charge' | 'actif' | 'passif', Block[]>;
};
