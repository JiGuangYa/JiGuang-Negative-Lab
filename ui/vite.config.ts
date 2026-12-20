import { defineConfig } from 'vitest/config'
export default defineConfig({
  base: './',
  test: { environment: 'jsdom', include: ['tests/**/*.test.ts*'], maxWorkers: 2 },
  server: { host: '127.0.0.1' },
})
