import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    include: ["tests/**/*.test.ts", "src/**/*.test.ts"],
    exclude: ["tests/akzeptanz/**", "e2e/**", "node_modules/**"],
    setupFiles: ["./tests/fallback-setup.ts"],
  },
});
