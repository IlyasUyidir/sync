// P1.7, P8.10: the built app carries no inline style (the CSP has no 'unsafe-inline'); libraries are in vendor-*.js.
import { readdirSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { expect, test } from '@playwright/test';

const DIST = resolve(import.meta.dirname, '../dist');

test('P8-4 the built app has no style attribute in its HTML or JavaScript output', () => {
  const html = readFileSync(`${DIST}/index.html`, 'utf8');
  expect(html).not.toMatch(/<style|\sstyle=/i);
  const own = readdirSync(`${DIST}/assets`).filter((f) => f.endsWith('.js') && !f.startsWith('vendor'));
  expect(readdirSync(`${DIST}/assets`).some((f) => f.startsWith('vendor'))).toBe(true);
  const js = own
    .map((f) => readFileSync(`${DIST}/assets/${f}`, 'utf8')).join('\n');
  expect(js.length).toBeGreaterThan(0);
  expect(js).not.toMatch(/\sstyle=["']|\bstyle:\s*\{/);
});
