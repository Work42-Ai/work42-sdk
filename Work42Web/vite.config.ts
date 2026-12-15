import { defineConfig } from "vite";

// Library mode: dist/index.js is the ES module the website imports.
// The one-file bundle the Work42 app copies into its resources is built by vite.bundle.config.ts.
export default defineConfig({
  build: {
    lib: { entry: "src/index.ts", formats: ["es"], fileName: () => "index.js" },
    outDir: "dist",
    emptyOutDir: true,
    sourcemap: true,
  },
  test: {
    environment: "happy-dom",
    include: ["tests/**/*.test.ts"],
  },
});
