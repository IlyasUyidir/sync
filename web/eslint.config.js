import { dirname, relative, resolve, sep } from 'node:path';
import js from '@eslint/js';
import globals from 'globals';
import reactHooks from 'eslint-plugin-react-hooks';
import tseslint from 'typescript-eslint';

const SRC = resolve(import.meta.dirname, 'src');

// P8.2: a plugin's screens import only web/src/core/ and their own folder, judged on the file a path resolves to. A path
// built from constants (`'../' + 'inv/a'`, `${'inv'}`) is worked out first; a Vite glob is judged on each of its patterns;
// a dynamic import or glob whose path the rule cannot know is refused, since it could reach any folder.
const pluginImports = {
  meta: {
    type: 'problem', schema: [],
    messages: {
      other: 'P8.2: a plugin imports only web/src/core/ and its own folder.',
      unknown: 'P8.2: a plugin\'s dynamic import or glob names its path as a constant.',
    },
  },
  create(context) {
    const [top, own] = relative(SRC, context.filename).split(sep);
    if (top !== 'plugins' || !own) return {};
    // the text of a constant path: a string, a template of constants, or constants joined by +
    const text = (n) => {
      if (typeof n?.value === 'string' && n.type === 'Literal') return n.value;
      if (n?.type === 'TemplateLiteral') {
        const parts = n.expressions.map(text);
        return parts.includes(undefined) ? undefined
          : n.quasis.map((q, i) => q.value.cooked + (parts[i] ?? '')).join('');
      }
      if (n?.type === 'BinaryExpression' && n.operator === '+') {
        const [l, r] = [text(n.left), text(n.right)];
        return l === undefined || r === undefined ? undefined : l + r;
      }
      return undefined;
    };
    const judge = (node, path) => {
      if (!/^[./]/.test(path)) return;
      const [t, p] = relative(SRC, resolve(dirname(context.filename), path)).split(sep);
      if (t !== 'core' && !(t === 'plugins' && p === own)) context.report({ node, messageId: 'other' });
    };
    const check = (source, dynamic = false) => {
      const path = text(source);
      if (path === undefined) {
        if (dynamic) context.report({ node: source, messageId: 'unknown' });
        return;
      }
      judge(source, path);
    };
    const fromSource = (node) => check(node.source);
    // typescript-eslint names the path `source` now (`argument` is deprecated); a type import is never dynamic
    const typeSource = (node) => node.source ?? node.argument?.literal;
    const glob = (node) => {
      const { callee } = node;
      if (callee.type !== 'MemberExpression' || callee.object.type !== 'MetaProperty' || callee.property.name !== 'glob') return;
      const arg = node.arguments[0];
      for (const one of arg?.type === 'ArrayExpression' ? arg.elements : [arg]) {
        const path = text(one);
        if (path === undefined) context.report({ node: one ?? node, messageId: 'unknown' });
        else if (!path.startsWith('!')) judge(one, path);
      }
    };
    return { ImportDeclaration: fromSource, ExportNamedDeclaration: fromSource, ExportAllDeclaration: fromSource,
      ImportExpression: (node) => check(node.source, true), TSImportType: (node) => check(typeSource(node)),
      CallExpression: glob };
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
