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
