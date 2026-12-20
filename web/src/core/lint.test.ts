// @vitest-environment node
import { ESLint } from 'eslint';
import { expect, test } from 'vitest';

async function lint(path: string, code: string) {
  const [r] = await new ESLint({ cwd: process.cwd() }).lintText(code, { filePath: path });
  return (r?.messages ?? []).map((m) => m.ruleId);
}

test('P8-1 a plugin screen importing another plugin\'s folder → lint fails', async () => {
  const rule = 'sync/plugin-imports';
  for (const from of ['../inv/a', '../../plugins/inv/a', './../inv/a', '../../core/../plugins/inv/a', '/src/plugins/inv/a']) {
    expect(await lint('src/plugins/home/X.tsx', `import { a } from '${from}';\nexport const b = a;\n`), from).toContain(rule);
  }
  expect(await lint('src/plugins/home/X.tsx', "export { a } from '../inv/a';\n")).toContain(rule);
  expect(await lint('src/plugins/home/X.tsx', 'export const a = import(`../inv/a`);\n')).toContain(rule);
  expect(await lint('src/plugins/home/X.tsx', 'export type A = import("../inv/a").A;\n')).toContain(rule);
  expect(await lint('src/plugins/home/X.tsx', "import { a } from '../../core/format';\nimport { b } from './b';\nexport const c = [a, b];\n"))
    .not.toContain(rule);
  expect(await lint('src/plugins/home/parts/X.tsx', "import { a } from '../local';\nimport { b } from '../../../core/format';\nexport const c = [a, b];\n"))
    .not.toContain(rule);
});

test('P8-5 a path built from constants, or a Vite glob, is judged like a written one; a path the rule cannot know is refused', async () => {
  const rule = 'sync/plugin-imports';
  const home = 'src/plugins/home/X.tsx';
  for (const code of [
    "export const a = import('../' + 'inv/a');\n",
    "export const a = import(`../${'inv'}/a`);\n",
    "const p = '../inv/a';\nexport const a = import(p);\n",
    "export const a = import.meta.glob('../inv/*.tsx');\n",
    "export const a = import.meta.glob(['./parts/*.tsx', '../*/x.tsx']);\n",
    "const g = '../inv/*.tsx';\nexport const a = import.meta.glob(g);\n",
    "export const a = import.meta.glob('./*.ts', { base: '../inv', eager: true });\n",
    "export const a = import.meta.glob('./*.ts', { base: '/src/plugins/inv' });\n",
    "const b = '../inv';\nexport const a = import.meta.glob('./*.ts', { base: b });\n",
    "const o = { base: '../inv' };\nexport const a = import.meta.glob('./*.ts', { ...o });\n",
    "const o = { base: '../inv' };\nexport const a = import.meta.glob('./*.ts', o);\n",
  ]) expect(await lint(home, code), code).toContain(rule);
  for (const code of [
    "export const a = import('./' + 'b');\n",
    "export const a = import.meta.glob('./parts/*.tsx');\n",
    "export const a = import.meta.glob(['../../core/*.ts', '!./parts/skip.tsx']);\n",
    "export const a = import.meta.glob('./*.ts', { base: './parts', eager: true });\n",
    "export const a = import.meta.glob('./*.ts', { base: '/src/core' });\n",
  ]) expect(await lint(home, code), code).not.toContain(rule);
});

test('P8-6 a plugin\'s source file that is not .ts or .tsx fails lint, whatever it imports', async () => {
  const rule = 'sync/plugin-imports';
  for (const ext of ['js', 'jsx', 'mjs', 'cjs', 'mts', 'cts']) {
    expect(await lint(`src/plugins/home/X.${ext}`, "export { a } from '../inv/a';\n"), ext).toContain(rule);
    expect(await lint(`src/plugins/home/X.${ext}`, "export const a = 1;\n"), ext).toContain(rule);
  }
  expect(await lint('src/plugins/home/X.mts', "const a: number = 1;\nexport default a;\n")).toContain(rule);
  expect(await lint('src/plugins/home/X.ts', "export const a = 1;\n")).not.toContain(rule);
});
