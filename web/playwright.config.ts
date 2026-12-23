import { defineConfig, devices } from '@playwright/test'

export default defineConfig({
  testDir: 'e2e',
  globalSetup: './e2e/fixtures.mjs',
  timeout: 60_000,
  workers: 4,
  fullyParallel: true,
  reporter: 'list',
  projects: [{ name: 'iphone', use: { baseURL: 'http://localhost:4176', serviceWorkers: 'block', locale: 'ru-RU', ...devices['iPhone 13 Pro'], browserName: 'webkit' } }],
  webServer: {
    command: 'node scripts/prepare.mjs && BLANK_HARNESS=1 npx vite build --outDir dist-test && npx vite preview --outDir dist-test --port 4176 --strictPort',
    url: 'http://localhost:4176/blank/e2e/harness.html', reuseExistingServer: true, timeout: 60_000,
  },
})
