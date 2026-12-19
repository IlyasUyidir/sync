// @vitest-environment node
import { ESLint } from 'eslint';
import { expect, test } from 'vitest';

async function lint(path: string, code: string) {
  const [r] = await new ESLint({ cwd: process.cwd() }).lintText(code, { filePath: path });
  return (r?.messages ?? []).map((m) => m.ruleId);
}

test('P8-1 a plugin screen importing another plugin\'s folder → lint fails', async () => {
  expect(await lint('src/plugins/home/X.tsx', "import { a } from '../inv/a';\nexport const b = a;\n")).toContain('no-restricted-imports');
  expect(await lint('src/plugins/home/X.tsx', "import { a } from '../../plugins/inv/a';\nexport const b = a;\n")).toContain('no-restricted-imports');
  expect(await lint('src/plugins/home/X.tsx', "import { a } from '../../core/format';\nimport { b } from './b';\nexport const c = [a, b];\n"))
    .not.toContain('no-restricted-imports');
});
