import { defineConfig } from '@playwright/test'
// Two runs at a time need two ports.
const port = process.env.JNL_E2E_PORT || '4186'
export default defineConfig({
  testDir: 'e2e',
  workers: 1,
  timeout: 60000,
  expect: { timeout: 5000 },
  use: {
    baseURL: `http://127.0.0.1:${port}`,
    headless: true,
    viewport: { width: 1440, height: 900 },
    trace: 'retain-on-failure',
    screenshot: 'only-on-failure',
    actionTimeout: 5000,
    contextOptions: { reducedMotion: 'reduce' },
  },
  webServer: { command: `pnpm dev --port ${port} --strictPort`, url: `http://127.0.0.1:${port}`, timeout: 30000 },
})
