import { defineConfig } from "vite";

// One self-contained script (no module syntax) that registers every element on load.
// The Work42 app copies dist/work42-web.bundle.js into its resources and serves it to its web views.
export default defineConfig({
  build: {
    lib: {
      entry: "src/index.ts",
      formats: ["iife"],
      name: "Work42Web",
      fileName: () => "work42-web.bundle.js",
    },
    outDir: "dist",
    emptyOutDir: false,
    sourcemap: false,
  },
});
