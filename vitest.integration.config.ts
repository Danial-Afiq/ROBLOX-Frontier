import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    include: ["tools/map-generator/test/**/*.integration.test.ts"],
    exclude: ["**/node_modules/**", "**/dist/**"],
  },
});

