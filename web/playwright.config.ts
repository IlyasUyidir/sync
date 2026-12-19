import { defineConfig } from '@playwright/test';

// P7.8: 1440×900 at device scale 2. CI runs in the I.10 image; elsewhere PW_CHROMIUM may name a local Chromium.
export default defineConfig({
  testDir: 'e2e',
  fullyParallel: false,
  workers: 1,
  reporter: [['list']],
  use: {
    baseURL: 'http://localhost:4173',
    viewport: { width: 1440, height: 900 },
    deviceScaleFactor: 2,
    launchOptions: process.env.PW_CHROMIUM ? { executablePath: process.env.PW_CHROMIUM } : {},
  },
  snapshotPathTemplate: '{testDir}/../test-results/shots/{arg}{ext}',
  webServer: { command: 'npm run build && npm run preview', url: 'http://localhost:4173', reuseExistingServer: true },
});
