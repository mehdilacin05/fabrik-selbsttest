import { defineConfig, devices } from "@playwright/test";

// Keine retries hier: die eine CI-Wiederholung setzt das Makefile-Ziel e2e.
export default defineConfig({
  testDir: "./tests/akzeptanz",
  forbidOnly: !!process.env.CI,
  use: {
    baseURL: process.env.BASE_URL,
    trace: "on-first-retry",
  },
  projects: [{ name: "chromium", use: { ...devices["Desktop Chrome"] } }],
});
