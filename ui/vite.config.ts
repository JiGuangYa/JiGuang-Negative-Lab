import { defineConfig } from 'vitest/config'
import { textSize } from './textSize'
export default defineConfig({
  base: './',
  css: { postcss: { plugins: [textSize] } },
  test: { environment: 'jsdom', include: ['tests/**/*.test.ts*'], maxWorkers: 2 },
  server: { host: '127.0.0.1' },
})
