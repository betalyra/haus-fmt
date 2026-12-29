import { defineConfig } from "vitest/config"

export default defineConfig({
  test: {
    globalSetup: "../../scripts/temporary-folder.ts",
    // There to end a test that hangs, not to judge its speed: a busy machine takes several times longer.
    testTimeout: 30_000,
  },
})
