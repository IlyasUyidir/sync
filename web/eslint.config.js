import js from '@eslint/js';
import globals from 'globals';
import reactHooks from 'eslint-plugin-react-hooks';
import tseslint from 'typescript-eslint';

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
    // P8.2: a plugin's screens import only web/src/core/ and their own folder.
    files: ['src/plugins/**/*.{ts,tsx}'],
    rules: {
      'no-restricted-imports': ['error', {
        patterns: [{ regex: '^(?:\\.\\./)+(?!core(?:/|$))[^.]',
          message: 'P8.2: a plugin imports only web/src/core/ and its own folder.' }],
      }],
    },
  },
);
