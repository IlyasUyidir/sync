import { readdirSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import ts from 'typescript';
import { afterEach, describe, expect, it } from 'vitest';
import { monthYear, plural, type IsoDate } from './format';
import { FR } from './fr';
import { SAID } from './fr.database';
import { currentLang, sayDb, setLang, tr } from './lang';

const SRC = resolve(import.meta.dirname, '..');
const MIGRATIONS = resolve(SRC, '../../db/migrations');
const holes = (s: string) => [...new Set(s.match(/\{\d\}/g) ?? [])].sort();

/** Every text of the code: what tr, msg and plural are given, a template with its holes. */
function texts(): Map<string, string> {
  const found = new Map<string, string>();
  for (const file of readdirSync(SRC, { recursive: true, encoding: 'utf8' })) {
    if (!/\.tsx?$/.test(file) || /\.test\.|\.d\.ts$/.test(file)) continue;
    const add = (s: string) => { if (/[A-Za-z]{2}/.test(s)) found.set(s.trim(), file); };
    const literals = (n: ts.Node): void => {
      if (ts.isStringLiteralLike(n)) add(n.text);
      else if (ts.isConditionalExpression(n)) { literals(n.whenTrue); literals(n.whenFalse); } else if (ts.isBinaryExpression(n)) literals(n.right);
    };
    const visit = (n: ts.Node): void => {
      if (ts.isCallExpression(n) && ts.isIdentifier(n.expression)) {
        if (n.expression.text === 'tr' || n.expression.text === 'msg') n.arguments.slice(0, 1).forEach(literals);
        if (n.expression.text === 'plural') n.arguments.slice(1).forEach(literals);
      }
      if (ts.isTaggedTemplateExpression(n) && ts.isIdentifier(n.tag) && n.tag.text === 'tr') {
        const t = n.template;
        add(ts.isNoSubstitutionTemplateLiteral(t) ? t.text : t.head.text + t.templateSpans.map((s, i) => `{${i}}${s.literal.text}`).join(''));
      }
      ts.forEachChild(n, visit);
    };
    visit(ts.createSourceFile(file, readFileSync(resolve(SRC, file), 'utf8'), ts.ScriptTarget.Latest, true));
  }
  return found;
}

/** The sentences a refusal of the database says, its holes numbered; the last migration that writes one is not looked for. */
function refusals(): string[] {
  const all = readdirSync(MIGRATIONS).map((f) => readFileSync(resolve(MIGRATIONS, f), 'utf8')).join('\n');
  return [...all.matchAll(/MESSAGE = (?:format\()?'((?:[^']|'')+)'[^;]*?HINT = 'SYNC-/g)].map(([, s = '']) => {
    let n = 0;
    return s.replaceAll("''", "'").replace(/%s/g, () => `{${n++}}`);
  });
}

afterEach(() => { setLang('en'); });

describe('the two languages', () => {
  it('every text of the code has its French', () => {
    const missing = [...texts()].filter(([s]) => !Object.hasOwn(FR, s)).map(([s, file]) => `${file}: ${s}`);
    expect(missing).toEqual([]);
  });
  it('every refusal of the database has its French', () => {
    const said = refusals();
    expect(said.length).toBeGreaterThan(100);
    setLang('fr');
    expect([...new Set(said)].filter((s) => sayDb(s) === s && SAID[s] !== s)).toEqual([]);
  });
  it('the French of a text uses no hole the English does not have', () => {
    for (const [en, fr] of [...Object.entries(FR), ...Object.entries(SAID)]) for (const h of holes(fr)) expect(holes(en), en).toContain(h);
  });
});

describe('tr', () => {
  it('English shows as written, its holes filled and its mark left out', () => {
    expect([tr('Save'), tr`Close ${'June'}`, tr('Open#year')]).toEqual(['Save', 'Close June', 'Open']);
  });
  it('French, with the spaces around it kept; a text it does not know stays as it is', () => {
    setLang('fr');
    expect([tr('Save'), tr(' due'), tr('Open'), tr('Open#year'), tr('Acme SARL')]).toEqual(['Enregistrer', ' échéance', 'Ouvrir', 'Ouvert', 'Acme SARL']);
  });
  it('a month is written as French does: small inside a sentence, d\' before a vowel', () => {
    setLang('fr');
    const month = tr('April');
    expect([monthYear('2025-04-30' as IsoDate), tr`Close ${month}`, tr`Closing ${month}`, tr`${month} is closed`]).toEqual(['Avril 2025', 'Clôturer avril', "Clôture d'avril", 'Avril est clôturé']);
  });
  it('none is one in French, and many in English', () => {
    expect(plural(0, 'day', 'days')).toBe('0 days');
    setLang('fr');
    expect([plural(0, 'day', 'days'), plural(1, 'day', 'days'), plural(2, 'day', 'days')]).toEqual(['0 jour', '1 jour', '2 jours']);
  });
});

describe('sayDb', () => {
  it('a sentence of the database, what it puts in it kept', () => {
    const [plain, filled] = ['Date is after today', 'Debit and credit differ by 12,50'];
    expect([sayDb(plain), sayDb(filled)]).toEqual([plain, filled]);
    setLang('fr');
    expect([sayDb(plain), sayDb(filled), sayDb('Something new')]).toEqual(["La date est après aujourd'hui", 'Débit et crédit diffèrent de 12,50', 'Something new']);
  });
});

it('the choice is kept for the next visit, and named on the page', () => {
  setLang('fr');
  expect([currentLang(), localStorage.getItem('sync-lang'), document.documentElement.lang]).toEqual(['fr', 'fr', 'fr']);
});
