// tokens.css is the contract hosts style against, so it ships as-is next to the bundle.
import { copyFileSync, mkdirSync } from "node:fs";

mkdirSync("dist", { recursive: true });
copyFileSync("src/tokens.css", "dist/tokens.css");
console.log("copied src/tokens.css -> dist/tokens.css");
