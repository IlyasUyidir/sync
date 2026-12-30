import { plural } from '../format';
import type { Core } from './core';
import { msg, sayDb, tr } from '../lang';

type Code = Core['codes'][number];
/** What each code is for, in a word or two; one the books add later keeps its own label. */
const SHORT: Record<string, string> = { T20: msg('Normal'), T10: msg('Reduced'), T14: msg('Electricity, transport'), T7_EM: msg('Meter rental'), T14_RI: msg('Green electricity'), T14_TR: msg('Urban transport'), T7: msg('Sugar, water'), EXPORT: msg('Export'), EXO: msg('Exempt'), EXO_D: msg('Exempt'), SUSP: msg('Suspended'), HC: msg('Out of scope') };
export const shortOf = (c: { code: string; label: string }) => { const name = SHORT[c.code]; return name === undefined ? sayDb(c.label) : tr(name); };
/** 12.5, as 12,5 %. */
export const percentOf = (rate: string) => `${rate.replace('.', ',')} %`;
const at = (c: Code, on: string) => c.rates.find((r) => r.valid_from <= on)?.rate ?? c.rates.at(-1)?.rate ?? '0';

export type Step = { on: string; label: string; now: boolean; later: boolean };
export type Path = { code: Code; look: number; points: { x: number; y: number }[] };
export type Drawing = { steps: (Step & { x: number })[]; paths: Path[]; ticks: { rate: string; y: number }[]; ends: { rate: string; codes: Code[] }[]; zero: Code[] };

const [LEFT, RIGHT, TOP, FOOT, MOST] = [110, 740, 44, 330, 6];

/** F1.15, C6.7: each taxable code's rate, from the year before the first change to the last one: a column for each day a rate changes. */
export function drawing(core: Pick<Core, 'codes' | 'as_of'>): Drawing {
  const taxed = core.codes.filter((c) => c.treatment === 'taxable' && c.active);
  const zero = core.codes.filter((c) => c.treatment !== 'taxable' && c.active);
  const today = core.as_of as string;
  const first = (c: Code) => c.rates.at(-1)?.valid_from ?? '';
  const days = [...new Set(taxed.flatMap((c) => c.rates.map((r) => r.valid_from as string).filter((d) => d !== first(c))))].sort().slice(1 - MOST);
  const before = `${Number((days[0] ?? today).slice(0, 4)) - 1}-12-31`;
  const cols = [before, ...(days.length ? days : [`${today.slice(0, 4)}-01-01`])];
  const present = cols.filter((d) => d <= today).at(-1);
  const steps = cols.map((on, n) => ({ on, label: n === 0 || on.endsWith('-01-01') ? on.slice(0, 4) : `${on.slice(5, 7)}/${on.slice(0, 4)}`, now: on === present, later: on > today, x: LEFT + ((RIGHT - LEFT) * n) / Math.max(1, cols.length - 1) }));
  const all = taxed.flatMap((c) => cols.map((d) => Number(at(c, d))));
  const [low, high] = [Math.min(...all), Math.max(...all)];
  const y = (r: string) => (high === low ? (TOP + FOOT) / 2 : TOP + ((high - Number(r)) * (FOOT - TOP)) / (high - low));
  const last = cols.at(-1) ?? today;
  const rateSort = (a: string, b: string) => Number(b) - Number(a);
  const ends = [...new Set(taxed.map((c) => at(c, last)))].sort(rateSort).map((rate) => ({
    rate, codes: taxed.filter((c) => at(c, last) === rate).sort((a, b) => Number(at(b, before) === rate) - Number(at(a, before) === rate) || Number(at(b, before)) - Number(at(a, before)) || Number(at(a, today)) - Number(at(b, today))) }));
  const look = (c: Code, n: number) => (at(c, before) === at(c, last) ? 0 : 1 + (n % 5));
  const drawn = ends.flatMap((e) => e.codes);
  const moving = drawn.filter((c) => look(c, 0) !== 0);
  return {
    steps, zero, ends,
    paths: drawn.map((code) => ({ code, look: look(code, moving.indexOf(code)), points: steps.map((s) => ({ x: s.x, y: y(at(code, s.on)) })) })),
    ticks: [...new Set(taxed.map((c) => at(c, before)))].sort(rateSort).map((rate) => ({ rate, y: y(rate) })),
  };
}

/** 7 rates become 2 in 2026; once no change is to come, how many there are. */
export function headline(d: Drawing): string {
  const next = d.steps.find((s) => s.later);
  if (!next) return plural(d.ends.length, 'rate', 'rates');
  const last = d.steps.at(-1);
  return tr`${d.paths.length} rates become ${d.ends.length} in ${last?.label ?? ''}`;
}
