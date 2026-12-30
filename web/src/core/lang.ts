// The language of the screens. The code is written in English; core/fr says the same in French. A text with holes is a
// template, tr`Closed by ${name}`, known to fr.ts as 'Closed by {0}'. What the database says (a refusal, a check of the
// close) comes in English too: `sayDb` finds it, holes included. The figures, the dates and what people typed never change.
import { useSyncExternalStore } from 'react';
import { FR } from './fr';
import { SAID } from './fr.database';

export type Lang = 'en' | 'fr';

const KEPT = 'sync-lang';
const subs = new Set<() => void>();

function first(): Lang {
  try {
    return localStorage.getItem(KEPT) === 'fr' ? 'fr' : 'en';
  } catch {
    return 'en';
  }
}

// the tests that draw no page have no document
const mark = () => { if (typeof document !== 'undefined') document.documentElement.lang = lang; };

let lang: Lang = first();
mark();

export function currentLang(): Lang {
  return lang;
}

function show(l: Lang): void {
  if (l === lang) return;
  lang = l;
  mark();
  subs.forEach((f) => { f(); });
}

export function setLang(l: Lang): void {
  try {
    localStorage.setItem(KEPT, l);
  } catch {
    // the choice lasts as long as the page
  }
  show(l);
}

// the other tabs follow
if (typeof window !== 'undefined') {
  window.addEventListener('storage', (e) => {
    if (e.key === KEPT) show(e.newValue === 'fr' ? 'fr' : 'en');
  });
}

/** A screen that calls it is drawn again, with all it holds, when the language changes. */
export function useLang(): Lang {
  return useSyncExternalStore((f) => { subs.add(f); return () => { subs.delete(f); }; }, () => lang);
}

// 'Open#year': one English word, two French ones; what follows # only tells them apart
const fill = (text: string, holes: readonly (string | number)[]) => text.replace(/#[a-z]+$/, '').replace(/\{(\d)\}/g, (_, n: string) => String(holes[Number(n)] ?? ''));

/** French writes a month in lower case inside a sentence, and « d'avril » for « de avril ». */
const MONTH = /(?<=\S )(Janvier|Février|Mars|Avril|Mai|Juin|Juillet|Août|Septembre|Octobre|Novembre|Décembre)(?!\p{L})/gu;
const inSentence = (text: string) => text.replace(MONTH, (m) => m.toLowerCase()).replace(/\bde (?=(avril|août|octobre)(?!\p{L}))/gu, "d'");

/** The French of a text, the spaces around it kept; without French, the text as it is. */
function french(text: string): string {
  const inner = text.trim();
  const fr = Object.hasOwn(FR, inner) ? FR[inner] : undefined;
  return fr === undefined ? text : text.replace(inner, () => fr);
}

export function tr(text: string | TemplateStringsArray, ...holes: (string | number)[]): string {
  const whole = typeof text === 'string' ? text : text.reduce((all, part, i) => `${all}{${i - 1}}${part}`);
  return lang === 'fr' ? inSentence(fill(french(whole), holes)) : fill(whole, holes);
}

/** Marks a text written outside a screen (a list of names), read by `tr` where it is shown. */
export function msg(text: string): string {
  return text;
}

// 'Closed by {0}' as a pattern; the most literal letters first, so a loose one never wins over a precise one
const PATTERNS = Object.entries(SAID).filter(([en]) => /\{\d\}/.test(en))
  .sort(([a], [b]) => b.replace(/\{\d\}/g, '').length - a.replace(/\{\d\}/g, '').length)
  .map(([en, fr]) => ({ re: new RegExp(`^${en.replace(/[.*+?^$()|[\]\\]/g, '\\$&').replace(/\{\d\}/g, '([^]*?)')}$`), fr }));

/** A list to choose from, its labels in the language of the screens. */
export function inWords<T extends { label: string }>(list: readonly T[]): T[] {
  return list.map((x) => ({ ...x, label: tr(x.label) }));
}

/** A sentence of the database, in the language of the screens; one it does not know stays as the database said it. */
export function sayDb(text: string): string {
  if (lang === 'en') return text;
  if (Object.hasOwn(SAID, text)) return SAID[text] ?? text;
  for (const { re, fr } of PATTERNS) {
    const m = re.exec(text);
    if (m) return fill(fr, m.slice(1).map(sayDb));
  }
  return french(text);
}
