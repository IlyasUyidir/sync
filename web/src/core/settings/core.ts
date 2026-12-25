import { useState } from 'react';
import type { Company as Card } from '../export/exportFile';
import type { IsoDate } from '../format';
import { useRpc } from '../api/useRpc';

export type Rate = { rate: string; valid_from: IsoDate; label: string };
export type TemplateLine = { side: 'D' | 'C'; account_source: 'fixed' | 'journal' | 'param'; account_no: string | null; account_param: string | null; allowed_prefix: string | null; amount_kind: 'ht' | 'tva' | 'ttc' | 'amount'; with_party: boolean };
/** F1.30: core.settings(). */
export type Core = {
  as_of: IsoDate; company: Card; missing: string[]; years: { id: number; label: string; starts_on: IsoDate; ends_on: IsoDate; status: string }[];
  journals: { code: string; label: string; kind: string; account_no: string | null; active: boolean; system: boolean }[];
  codes: { code: string; label: string; treatment: string; active: boolean; rates: Rate[] }[];
  templates: { code: string; version: number; label: string; journal: string; active: boolean; lines: TemplateLine[] }[];
};
/** core.settings_use(): the months, and what each journal holds. */
export type Use = { months: { year_id: number; starts_on: IsoDate; status: string }[]; journals: { code: string; entries: number; last_ref: string; last_on: IsoDate }[] };

/** What was read last stays until it is read again. */
export function useKept<T>(now: T | undefined): T | undefined {
  const [last, setLast] = useState(now);
  if (now !== undefined && now !== last) setLast(now);
  return now ?? last;
}
export const useCore = (asked = true) => useKept(useRpc<Core>('core', 'settings', asked ? undefined : null));
export const useUse = () => useKept(useRpc<Use>('core', 'settings_use'));
