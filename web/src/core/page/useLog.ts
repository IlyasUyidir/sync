import { useEffect, useState } from 'react';
import { said, type Said } from '../api/action';
import { rpc } from '../api/client';
import { useRpc } from '../api/useRpc';
import { dateArg } from '../journal/JournalList';
import { tr } from '../lang';

type Page<R> = { rows: R[]; next: string | number | null };

/** F1.25: a log a page at a time, newest first: what the filters let through, and the pages asked for after the first one. */
export function useLog<R, X extends Page<R> = Page<R>>(name: string, filters: Record<string, unknown>): { page: X | undefined; rows: R[]; more: (() => void) | null; fetching: boolean; refused: Said | null } {
  const key = JSON.stringify(filters);
  const first = useRpc<X>('core', name, { filters });
  const [shown, setShown] = useState<X | undefined>(first);
  if (first && first !== shown) setShown(first);
  const [rest, setRest] = useState<{ of: X | undefined; rows: R[]; next: Page<R>['next'] }>({ of: undefined, rows: [], next: null });
  const [fetching, setFetching] = useState(false);
  const [failed, setFailed] = useState<{ of: X | undefined; why: Said } | null>(null);
  const page = first ?? shown;
  const mine = rest.of !== undefined && rest.of === page;
  const next = mine ? rest.next : page?.next ?? null;
  const more = next === null || fetching ? null : () => {
    setFetching(true);
    setFailed(null);
    void rpc<Page<R>>('core', name, { filters: JSON.parse(key) as unknown, after: next }).then((p) => {
      setRest((r) => ({ of: page, rows: [...(r.of === page ? r.rows : []), ...p.rows], next: p.next }));
    }, (e: unknown) => { setFailed({ of: page, why: said(e, tr('No answer from the server: try again')) }); }).finally(() => { setFetching(false); });
  };
  return { page, rows: [...(page?.rows ?? []), ...(mine ? rest.rows : [])], more, fetching: fetching || first === undefined, refused: failed !== null && failed.of === page ? failed.why : null };
}

type Typed = Record<string, string | boolean>;
/** What typed filters send: a day not whole yet is left out. */
const sent = (typed: Typed): Record<string, unknown> => Object.fromEntries(Object.entries(typed)
  .map(([k, v]): [string, unknown] => [k, k === 'from' || k === 'to' ? dateArg(String(v)) ?? '' : typeof v === 'string' ? v.trim() : v]).filter(([, v]) => v !== '' && v !== false));

/** What is typed in a filter, once typing pauses. */
export function useFilters<T extends Typed>(blank: T): { typed: T; set: (more: Partial<T>) => void; filters: Record<string, unknown> } {
  const [typed, setTyped] = useState(blank);
  const [filters, setFilters] = useState(() => sent(blank));
  useEffect(() => {
    const t = setTimeout(() => { setFilters((f) => { const n = sent(typed); return JSON.stringify(n) === JSON.stringify(f) ? f : n; }); }, 300);
    return () => { clearTimeout(t); };
  }, [typed]);
  return { typed, set: (more) => { setTyped((t) => ({ ...t, ...more })); }, filters };
}

/** Every row a log has under some filters, for a file. */
export async function everyRow<R>(name: string, filters: Record<string, unknown>): Promise<R[]> {
  const rows: R[] = [];
  let after: Page<R>['next'] = null;
  do {
    const p: Page<R> = await rpc<Page<R>>('core', name, { filters, after, size: 5000 });
    rows.push(...p.rows);
    after = p.next;
  } while (after !== null);
  return rows;
}
