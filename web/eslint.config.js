import { dirname, relative, resolve, sep } from 'node:path';
import js from '@eslint/js';
import globals from 'globals';
import reactHooks from 'eslint-plugin-react-hooks';
import tseslint from 'typescript-eslint';

const SRC = resolve(import.meta.dirname, 'src');

// P8.2: a plugin's screens import only web/src/core/ and their own folder, judged on the file a path resolves to.
const pluginImports = {
  meta: { type: 'problem', schema: [], messages: { other: 'P8.2: a plugin imports only web/src/core/ and its own folder.' } },
  create(context) {
    const [top, own] = relative(SRC, context.filename).split(sep);
    if (top !== 'plugins' || !own) return {};
    // a string, or a template with no expression in it (`../inv/a`)
    const text = (n) => (typeof n?.value === 'string' ? n.value
      : n?.type === 'TemplateLiteral' && n.expressions.length === 0 ? n.quasis[0]?.value.cooked : undefined);
    const check = (source) => {
      const path = text(source);
      if (path === undefined || !/^[./]/.test(path)) return;
      const [t, p] = relative(SRC, resolve(dirname(context.filename), path)).split(sep);
      if (t !== 'core' && !(t === 'plugins' && p === own)) context.report({ node: source, messageId: 'other' });
    };
    const fromSource = (node) => check(node.source);
    return { ImportDeclaration: fromSource, ExportNamedDeclaration: fromSource, ExportAllDeclaration: fromSource,
      ImportExpression: fromSource, TSImportType: (node) => check(node.argument?.literal ?? node.argument) };
  },
};

export default tseslint.config(
  { ignores: ['dist', 'test-results', 'playwright-report'] },
  {
    files: ['**/*.{ts,tsx}'],
    extends: [js.configs.recommended, ...tseslint.configs.strict],
    languageOptions: { globals: { ...globals.browser, ...globals.node } },
    plugins: { 'react-hooks': reactHooks },
    rules: {
      ...reactHooks.configs.recommended.rules,
      '@typescript-eslint/no-explicit-any': 'error', // P8.9
      'no-restricted-syntax': ['error', { selector: "JSXAttribute[name.name='style']", message: 'P8.10: no style attribute; use a class, or setProperty for a run-time value.' }],
    },
  },
  {
    files: ['src/plugins/**/*.{ts,tsx}'],
    plugins: { sync: { rules: { 'plugin-imports': pluginImports } } },
    rules: { 'sync/plugin-imports': 'error' },
  },
);
