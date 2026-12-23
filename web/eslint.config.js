import { dirname, relative, resolve, sep } from 'node:path';
import js from '@eslint/js';
import globals from 'globals';
import reactHooks from 'eslint-plugin-react-hooks';
import tseslint from 'typescript-eslint';

const ROOT = import.meta.dirname; // Vite's root: a path starting with / is read from here
const SRC = resolve(ROOT, 'src');
// P8.2: what a plugin's screens are written in; any other source file in a plugin's folder fails lint
const SOURCES = 'ts,tsx';
const OTHER_SOURCES = 'js,jsx,mjs,cjs,mts,cts';

// P8.2: a plugin's screens import only web/src/core/ and their own folder, judged on the file a path resolves to. A path
// built from constants (`'../' + 'inv/a'`, `${'inv'}`) is worked out first; a Vite glob is judged on each of its patterns;
// a dynamic import or glob whose path the rule cannot know is refused, since it could reach any folder. A glob's `base`
// is resolved as Vite does (from the importer, or from the root for /) and its patterns are judged from there.
const pluginImports = {
  meta: {
    type: 'problem', schema: [],
    messages: {
      other: 'P8.2: a plugin imports only web/src/core/ and its own folder.',
      unknown: 'P8.2: a plugin\'s dynamic import or glob names its path as a constant.',
      extension: 'P8.2: a plugin\'s source files are .ts or .tsx.',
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
    const at = (from, path) => (path.startsWith('/') ? resolve(ROOT, `.${path}`) : resolve(from, path));
    const judge = (node, path, from = dirname(context.filename)) => {
      if (!/^[./]/.test(path)) return;
      const [t, p] = relative(SRC, at(from, path)).split(sep);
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
      const [arg, options] = node.arguments;
      let from = dirname(context.filename);
      if (options) {
        if (options.type !== 'ObjectExpression') return context.report({ node: options, messageId: 'unknown' });
        for (const o of options.properties) {
          // a spread or a computed key could hold a base
          if (o.type !== 'Property' || o.computed) return context.report({ node: o, messageId: 'unknown' });
          if ((o.key.name ?? o.key.value) !== 'base') continue;
          const base = text(o.value);
          if (base === undefined || !/^[./]/.test(base)) return context.report({ node: o.value, messageId: 'unknown' });
          from = at(from, base);
        }
      }
      for (const one of arg?.type === 'ArrayExpression' ? arg.elements : [arg]) {
        const path = text(one);
        if (path === undefined) context.report({ node: one ?? node, messageId: 'unknown' });
        else if (!path.startsWith('!')) judge(one, path, from);
      }
    };
    const ext = context.filename.split('.').pop();
    return { Program: (node) => { if (!SOURCES.split(',').includes(ext)) context.report({ node, messageId: 'extension' }); },
      ImportDeclaration: fromSource, ExportNamedDeclaration: fromSource, ExportAllDeclaration: fromSource,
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
    // a PDF page is no element of the document: its engine takes its look as `style` (F11.1)
    files: ['src/**/*Pdf.tsx'],
    rules: { 'no-restricted-syntax': 'off' },
  },
  {
    files: [`src/plugins/**/*.{${OTHER_SOURCES}}`],
    languageOptions: { parser: tseslint.parser, parserOptions: { ecmaFeatures: { jsx: true } } },
  },
  {
    files: [`src/plugins/**/*.{${SOURCES},${OTHER_SOURCES}}`],
    plugins: { sync: { rules: { 'plugin-imports': pluginImports } } },
    rules: { 'sync/plugin-imports': 'error' },
  },
);
