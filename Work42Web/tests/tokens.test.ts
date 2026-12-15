import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

const tokensCss = readFileSync("src/tokens.css", "utf8");
const lightBlock = tokensCss.slice(tokensCss.indexOf(":root {"), tokensCss.indexOf(":root.dark"));
const darkBlock = tokensCss.slice(tokensCss.indexOf(":root.dark"), tokensCss.indexOf(".w42-glass"));

function sources(): { file: string; text: string }[] {
  const dirs = ["src", join("src", "components")];
  return dirs.flatMap((dir) =>
    readdirSync(dir)
      .filter((name) => name.endsWith(".ts"))
      .map((name) => ({ file: join(dir, name), text: readFileSync(join(dir, name), "utf8") })),
  );
}

function definedTokens(block: string): Set<string> {
  return new Set([...block.matchAll(/^\s*(--w42-[a-z0-9-]+)\s*:/gm)].map((m) => m[1]));
}

describe("tokens.css", () => {
  const light = definedTokens(lightBlock);
  const dark = definedTokens(darkBlock);

  it("names the colour tokens exactly like the app", () => {
    for (const name of [
      "--w42-backdrop",
      "--w42-surface",
      "--w42-elevated",
      "--w42-text-primary",
      "--w42-text-secondary",
      "--w42-text-tertiary",
      "--w42-accent",
      "--w42-accent-fg",
      "--w42-on-accent",
      "--w42-separator",
      "--w42-chip-fill",
      "--w42-chip-stroke",
      "--w42-success",
      "--w42-danger",
    ]) {
      expect(light.has(name), `${name} (light)`).toBe(true);
      expect(dark.has(name), `${name} (dark)`).toBe(true);
    }
  });

  it("defines the Liquid Glass tokens for light and dark", () => {
    for (const name of [
      "--w42-glass-fill",
      "--w42-glass-tint",
      "--w42-glass-stroke",
      "--w42-glass-shadow",
      "--w42-capsule-tint",
      "--w42-capsule-fg",
    ]) {
      expect(light.has(name), `${name} (light)`).toBe(true);
      expect(dark.has(name), `${name} (dark)`).toBe(true);
    }
  });

  it("ships the card, control and motion tokens the spec names", () => {
    expect(lightBlock).toContain("--w42-card-radius: 10px");
    expect(lightBlock).toContain("--w42-card-pad-y: 14px");
    expect(lightBlock).toContain("--w42-card-pad-x: 16px");
    expect(lightBlock).toContain("--w42-motion: 200ms ease");
    expect(lightBlock).toContain("--w42-motion-fast: 150ms ease");
    expect(lightBlock).toContain("--w42-pill-height");
    expect(lightBlock).toContain("--w42-pill-radius");
  });

  it("defines the .w42-glass treatment with a solid fallback", () => {
    const glass = tokensCss.slice(tokensCss.indexOf(".w42-glass {"));
    expect(glass).toContain("backdrop-filter");
    expect(glass).toContain("var(--w42-glass-fill)");
    expect(glass).toContain("@supports not");
    expect(glass).toContain("var(--w42-surface)");
  });
});

describe("components use tokens only", () => {
  it("contain no literal colour", () => {
    for (const { file, text } of sources()) {
      expect(text.match(/#[0-9a-fA-F]{3,8}\b/g), `${file}: hex colour`).toBeNull();
      expect(text.match(/\b(?:rgb|rgba|hsl|hsla)\(/g), `${file}: rgb/hsl colour`).toBeNull();
    }
  });

  it("carry no per-site fallback", () => {
    for (const { file, text } of sources()) {
      expect(text.match(/var\(--w42-[a-z0-9-]+\s*,/g), `${file}: var() with a fallback`).toBeNull();
    }
  });

  it("only reference tokens that tokens.css defines, in light and dark", () => {
    const light = definedTokens(lightBlock);
    const dark = definedTokens(darkBlock);
    const used = new Set<string>();
    for (const { text } of sources()) for (const m of text.matchAll(/var\((--w42-[a-z0-9-]+)\)/g)) used.add(m[1]);
    expect(used.size).toBeGreaterThan(10);
    for (const name of used) {
      expect(light.has(name) || lightBlock.includes(`${name}:`), `${name} defined`).toBe(true);
      // Layout tokens (spacing, radii, type, motion) are theme-independent: only colours need a dark value.
      if (/--w42-(backdrop|surface|elevated|text-|accent|on-accent|separator|chip-|success|warning|danger|glass-|capsule-)/.test(name)) {
        expect(dark.has(name), `${name} has a dark value`).toBe(true);
      }
    }
  });
});
