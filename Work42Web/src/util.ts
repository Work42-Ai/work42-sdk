// Small helpers shared by the plugin page components.

import { W42Symbol, lucideName } from "./components/symbol";

const entities: Record<string, string> = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };

/** Escapes text for HTML. Every value that comes from plugin data goes through this. */
export function esc(value: unknown): string {
  return String(value ?? "").replace(/[&<>"']/g, (c) => entities[c]);
}

/** `release-captain` -> `Release Captain`. */
export function titleCase(id: string): string {
  return id
    .split(/[-_\s]+/)
    .filter(Boolean)
    .map((w) => w[0].toUpperCase() + w.slice(1))
    .join(" ");
}

/** An inline symbol; the host serves the glyph PNGs (see W42Symbol.base). */
export function symbol(name: string | undefined, extra = ""): string {
  return name && W42Symbol.enabled && lucideName(name) ? `<w42-symbol name="${esc(name)}" ${extra}></w42-symbol>` : "";
}

/**
 * A widget's glyph wherever the page refers to it: the widget's own image when it has one (Linear's mark, say), else its
 * Lucide icon, else nothing (the caller falls back to the title's initial). Only a PNG data URI is accepted as the image.
 */
export function widgetGlyph(widget: { icon?: string; iconImage?: string } | undefined, fallbackIcon?: string): string {
  const image = widget?.iconImage;
  if (image && /^data:image\/png;base64,[A-Za-z0-9+/=]+$/.test(image)) {
    return `<img src="${esc(image)}" alt="" style="display:block;width:1em;height:1em;object-fit:contain">`;
  }
  return symbol(widget?.icon ?? fallbackIcon);
}

type Gate = {
  op?: string;
  namespace?: string;
  key?: string;
  value?: unknown;
  and?: Gate[];
  or?: Gate[];
};

/**
 * A stage's entry gate in plain words. The workflow engine stores gates as JSON over the session's storage;
 * the page shows what it means ("Needs release/version") and keeps the raw JSON a click away.
 */
export function gateWords(gate: string | undefined): string {
  if (!gate) return "No conditions: the session can enter this step any time.";
  let parsed: Gate;
  try {
    parsed = JSON.parse(gate) as Gate;
  } catch {
    return gate;
  }
  return describeGate(parsed);
}

function describeGate(g: Gate): string {
  if (g.and) return g.and.map(describeGate).join(" and ");
  if (g.or) return g.or.map((x) => (x.and ? `(${describeGate(x)})` : describeGate(x))).join(" or ");
  return describeLeaf(g);
}

function describeLeaf(g: Gate): string {
  const where = g.namespace && g.key ? `${g.namespace}/${g.key}` : (g.key ?? "a value");
  switch (g.op) {
    case "exists":
      return `${where} is set`;
    case "equals":
      return `${where} equals ${JSON.stringify(g.value)}`;
    case "notEquals":
      return `${where} is not ${JSON.stringify(g.value)}`;
    default:
      return `${where} ${g.op ?? "matches"}${g.value !== undefined ? " " + JSON.stringify(g.value) : ""}`;
  }
}

function gateNode(g: Gate): string {
  if (g.and) return `All conditions must be true:<ul>${g.and.map((x) => `<li>${gateNode(x)}</li>`).join("")}</ul>`;
  if (g.or) return `Either path can satisfy this gate:<ul>${g.or.map((x) => `<li>${gateNode(x)}</li>`).join("")}</ul>`;
  return `${esc(describeLeaf(g))}.`;
}

/** The longest a tagline may be. */
export const TAGLINE_MAX = 120;

/**
 * The one-line tagline of a plugin: its own `tagline` when it has one, else the first sentence of its description; either way cut at
 * `TAGLINE_MAX` characters on a word boundary, with an ellipsis. The description itself is only ever shown as the description.
 */
export function shortTagline(tagline: string | undefined, description: string | undefined, max = TAGLINE_MAX): string {
  const own = (tagline ?? "").replace(/\s+/g, " ").trim();
  const text = own || ((description ?? "").replace(/\s+/g, " ").trim().match(/^.*?[.!?](?=\s|$)/)?.[0] ?? (description ?? "").replace(/\s+/g, " ").trim());
  if (text.length <= max) return text;
  const cut = text.slice(0, max - 1);
  return `${cut.slice(0, Math.max(cut.lastIndexOf(" "), Math.floor(max / 2))).replace(/[\s,;:.\-–—]+$/, "")}…`;
}

/** `smooth` unless the person asked for reduced motion. */
export function scrollBehavior(): ScrollBehavior {
  return typeof matchMedia === "function" && matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth";
}

function inlineMarkdown(text: string): string {
  return esc(text)
    .replace(/\*\*(.+?)\*\*/g, "<strong>$1</strong>")
    .replace(/`([^`]+)`/g, "<code>$1</code>")
    .replace(/\*([^*]+)\*/g, "<em>$1</em>");
}

/** The small markdown subset a SKILL.md uses: headings, bullets, fenced code, bold, code and emphasis. Everything is escaped first. */
export function renderMarkdown(text: string): string {
  let out = "";
  let code = false;
  let buffer: string[] = [];
  for (const line of text.split("\n")) {
    if (line.startsWith("```")) {
      if (code) {
        out += `<pre>${esc(buffer.join("\n"))}</pre>`;
        buffer = [];
      }
      code = !code;
      continue;
    }
    if (code) {
      buffer.push(line);
      continue;
    }
    const heading = line.match(/^(#{1,6})\s+(.*)/);
    if (heading) {
      const level = Math.min(heading[1].length, 3);
      out += `<h${level}>${inlineMarkdown(heading[2])}</h${level}>`;
      continue;
    }
    if (/^[-*] /.test(line)) {
      out += `<div class="li">• ${inlineMarkdown(line.slice(2))}</div>`;
      continue;
    }
    if (line.trim()) out += `<p>${inlineMarkdown(line)}</p>`;
  }
  if (buffer.length) out += `<pre>${esc(buffer.join("\n"))}</pre>`;
  return out;
}

/** A stage's entry gate as readable HTML: nested "All conditions…" / "Either path…" lists, one condition per line. */
export function gateHtml(gate: string | undefined): string {
  if (!gate) return "No entry gate is declared. New sessions begin here.";
  try {
    return gateNode(JSON.parse(gate) as Gate);
  } catch {
    return esc(gate);
  }
}

/** Pretty-prints a stored gate for the "raw" disclosure; falls back to the text itself. */
export function prettyGate(gate: string | undefined): string {
  if (!gate) return "";
  try {
    return JSON.stringify(JSON.parse(gate), null, 2);
  } catch {
    return gate;
  }
}

/** Joins a list for a sentence: "a", "a and b", "a, b and c". */
export function sentenceList(items: string[]): string {
  if (items.length <= 1) return items.join("");
  return `${items.slice(0, -1).join(", ")} and ${items[items.length - 1]}`;
}

/** `{ n: 1, one: "session", many: "sessions" }` -> "1 session". */
export function count(n: number, one: string, many = `${one}s`): string {
  return `${n} ${n === 1 ? one : many}`;
}

/** The stage colour for the current theme (the publisher chose it, so it is data, not a token). */
export function stageColor(stage: { colorLight?: string; colorDark?: string }): string | undefined {
  const root = document.documentElement;
  const dark = root.classList.contains("dark") || root.getAttribute("data-theme") === "dark";
  return (dark ? stage.colorDark : stage.colorLight) ?? stage.colorLight ?? stage.colorDark;
}

/** Parses an element's `data` property from either an object or a JSON string attribute. */
export function readData<T>(host: HTMLElement, value: T | undefined): T | undefined {
  if (value) return value;
  const attr = host.getAttribute("data");
  if (!attr) return undefined;
  try {
    return JSON.parse(attr) as T;
  } catch {
    return undefined;
  }
}
