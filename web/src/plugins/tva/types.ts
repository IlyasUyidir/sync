import type { Amount, IsoDate } from '../../core/format';

export type Status = 'running' | 'to_prepare' | 'preparing' | 'submitted' | 'validated' | 'filed' | 'paid';
export type Period = { period_from: IsoDate; period_to: IsoDate; status: Status; deadline: IsoDate; late: boolean; due: Amount | null; new_credit: Amount | null };
export type Item = {
  section: string; code: string; date: IsoDate; base: Amount; tax: Amount; refused: Amount; late: boolean; status: 'counted' | 'no_evidence' | 'expired'; entry_id: number; ref: string | null; entry_date: IsoDate | null;
  label: string | null; party: string | null; payment_entry_id: number | null; payment_ref: string | null; payment_date: IsoDate | null;
};
export type Draft = { id: string; version: number; status: 'draft' | 'submitted' | 'rejected' | 'posted'; date: IsoDate; mine: boolean; maker: string | null; reason: string | null; entry_id: number | null; ref: string | null };
/** F6.65: tva.screen(). */
export type Page = {
  as_of: IsoDate; regime: 'encaissements' | 'debits'; periodicity: 'monthly' | 'quarterly'; periods: Period[]; period_from: IsoDate; period_to: IsoDate; id: string | null; status: Status; validated: boolean;
  deadline: IsoDate; days_left: number; late: boolean; waits_for: IsoDate | null; collected: Amount; deductible_goods: Amount; deductible_assets: Amount; credit_in: Amount; due: Amount; new_credit: Amount; refused: Amount;
  sections: { section: string; code: string; label: string; base: Amount; tax: Amount; refused: Amount }[]; items: Item[]; items_more: number;
  unmatched: { line_id: number; ref: string; date: IsoDate; party: string; open_amount: Amount }[]; settlement: Draft | null; payment: Draft | null; nonded: Draft | null;
  filed_on: IsoDate | null; receipt: string | null; paid: Amount | null; paid_on: IsoDate | null; journals: { code: string; label: string }[];
};
type Signed = { by: string | null; on: IsoDate } | null;
/** F6.66: tva.signers(): who takes each step (a role one person holds), and who took it, on which day of the books. */
export type Signers = { accountant: string | null; finance_manager: string | null; prepared: Signed; stamped: Signed; filed: Signed };
