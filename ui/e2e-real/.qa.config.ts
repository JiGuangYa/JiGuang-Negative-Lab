import { defineConfig } from '@playwright/test'
export default defineConfig({
  testDir: '.',
  workers: 2, fullyParallel: true,
  timeout: 180000,
  expect: { timeout: 10000 },
  reporter:
    process.env.JNL_FEATURE_COVERAGE === '1'
      ? [['list'], ['./features.ts']]
      : 'list',
  webServer:
    process.platform === 'win32'
      ? undefined
      : {
          cwd: '..',
          command: 'pnpm dev --host 127.0.0.1 --port 4297 --strictPort',
          url: 'http://127.0.0.1:4297',
          timeout: 30000, reuseExistingServer: true,
        },
})
