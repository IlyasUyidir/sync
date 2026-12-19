import { defineConfig } from 'vitest/config';
import react from '@vitejs/plugin-react';

// P1.7: no inline style or script in the built output; P8-4 checks it.
export default defineConfig({
  plugins: [react()],
  build: { assetsInlineLimit: 0, cssCodeSplit: true },
  test: { environment: 'jsdom', include: ['src/**/*.test.ts', 'src/**/*.test.tsx'], passWithNoTests: true },
});
