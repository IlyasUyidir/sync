// P1.7, P8.10: the built app carries no inline style (the CSP has no 'unsafe-inline'); libraries are in vendor-*.js.
import { readdirSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { expect, test } from '@playwright/test';

const DIST = resolve(import.meta.dirname, '../dist');

/** Every way the app's own code could write a style attribute, a style object or a style property, as it appears once built;
 * a CSS custom property set at run time is the one way allowed (P8.10). */
const STYLE = [
  /<style\b/i,
  /\sstyle\s*=\s*["'`]?/i,
  /\.setAttribute\(\s*["'`]style["'`]/,
  /[{,]\s*["'`]?style["'`]?\s*:/,
  /\.style(?:\.[\w$]+|\[[^\]]+\])?\s*=(?!=)/,
  /\.setProperty\(\s*["'`](?!--)/,
];

function inlineStyles(code: string): string[] {
  return STYLE.flatMap((re) => code.match(new RegExp(re.source, `${re.flags}g`)) ?? []);
}

test('P8-4 the built app has no style attribute in its HTML or JavaScript output', () => {
  // the check itself finds each way of writing one, and not a class or a CSS custom property set at run time
  for (const bad of ['<div style = "display:none">', 'el.setAttribute("style", "width:97px")', 'jsx("div",{style:s})',
    'jsx("div",{className:a,style:{color:"red"}})', 'h("div",{"style":s})', 'el.style.cssText="color:red"', '<style>a{}</style>',
    'el.style.width="44px"', 'el.style["color"]="red"', 'el.style.setProperty("color","red")']) {
    expect(inlineStyles(bad), bad).not.toEqual([]);
  }
  expect(inlineStyles('jsx("div",{className:"tile",children:a}); el.style.setProperty("--w","97px"); s.style===t')).toEqual([]);

  const html = readFileSync(`${DIST}/index.html`, 'utf8');
  expect(inlineStyles(html)).toEqual([]);
  // the pages of a PDF and the cells of a workbook are drawn by their engines, not in the document (F11.1)
  const own = readdirSync(`${DIST}/assets`).filter((f) => f.endsWith('.js') && !/^(vendor|excel-|\w*Pdf-)/.test(f));
  expect(readdirSync(`${DIST}/assets`).some((f) => f.startsWith('vendor'))).toBe(true);
  const js = own.map((f) => readFileSync(`${DIST}/assets/${f}`, 'utf8')).join('\n');
  expect(js.length).toBeGreaterThan(0);
  expect(inlineStyles(js)).toEqual([]);
});
