import { define, render } from "../define";
import type { PluginPageData } from "../plugin-page-data";
import { searchPlugins } from "../search";
import { esc, symbol } from "../util";
import { DataElement, headingCss } from "./base";

/**
 * `<w42-plugin-search>`: the marketplace home. A photo hero with the search field inside it, then the plugin cards.
 *
 * `data` is an array of `PluginPageData`. Attributes: `photo` (hero image URL), `headline`, `statuses` (JSON object of
 * plugin id -> `installed` | `update`, used by the app to show Installed/Update on the cards).
 * Fires `w42-open` with `{ id }` when a card is chosen.
 */
export class W42PluginSearch extends DataElement<PluginPageData[]> {
  static observedAttributes = ["photo", "headline", "statuses", "install-hint", "headless", "query"];
  // Not named like its attribute: React 19 sets a custom element's same-named property instead of the attribute.
  private needle = "";

  attributeChangedCallback(): void {
    if (this.isConnected) this.paint();
  }

  // Not named like its attribute: a framework that sets properties on custom elements (React 19) would overwrite a method.
  private statusMap(): Record<string, string> {
    try {
      return JSON.parse(this.getAttribute("statuses") ?? "{}") as Record<string, string>;
    } catch {
      return {};
    }
  }

  protected paint(): void {
    const all = this.data ?? [];
    const photo = this.getAttribute("photo");
    const headline = this.getAttribute("headline") ?? "Plugins for the way you work.";
    const hint = this.getAttribute("install-hint");
    // `headless`: the host draws its own banner (the website does, like its other pages) and drives the search with `query`.
    const headless = this.hasAttribute("headless");
    if (headless) this.needle = this.getAttribute("query") ?? "";
    const root = render(
      this,
      `:host { display: block; color: var(--w42-text-primary); font-family: var(--w42-font-sans); }
       ${headingCss}
       .hero { position: relative; display: flex; flex-direction: column; justify-content: flex-end; gap: var(--w42-space-4);
               min-height: 260px; padding: var(--w42-space-8) var(--w42-space-6); border-radius: var(--_hero-radius, var(--w42-radius-window)); overflow: hidden;
               background: var(--w42-elevated) ${photo ? `url("${esc(photo)}") center / cover` : ""}; }
       .hero::after { content: ""; position: absolute; inset: 0; pointer-events: none;
                      background: var(--w42-hero-scrim), var(--w42-glass-tint); }
       .hero > * { position: relative; z-index: 1; }
       h1 { margin: 0; font-weight: var(--w42-weight-display); font-size: var(--w42-font-size-display); letter-spacing: var(--w42-letter-spacing-display); color: var(--w42-hero-fg); }
       .search { max-width: 520px; }
       .corner { position: absolute; top: var(--w42-space-4); right: var(--w42-space-4); z-index: 2; }
       .listing { box-sizing: border-box; width: min(var(--w42-listing-column), calc(100% - 48px)); margin: var(--w42-space-8) auto 0; padding: 0; }
       .results-heading { display: flex; justify-content: space-between; margin-bottom: var(--w42-space-6); font-family: var(--w42-font-mono);
                          font-size: var(--w42-font-size-small); color: var(--w42-text-secondary); }
       .results-heading > span:last-child { color: var(--w42-text-tertiary); }
       .grid { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: var(--w42-listing-gap); }
       .empty { text-align: center; padding: 72px var(--w42-space-6); background: var(--w42-elevated); border-radius: var(--w42-listing-radius); }
       .empty > span { font-size: 40px; color: var(--w42-accent); }
       .empty h2 { margin: var(--w42-space-4) 0; font-size: var(--w42-font-size-heading); letter-spacing: -0.02em; overflow-wrap: anywhere; }
       .empty p { color: var(--w42-text-secondary); margin-bottom: var(--w42-space-6); }
       .empty button { border: 0; border-radius: var(--w42-pill-radius); padding: 6px 22px; font: inherit; font-size: 13px; font-weight: 500; cursor: pointer;
                       background: color-mix(in srgb, var(--w42-accent) 13%, transparent); color: var(--w42-accent-fg); }
       .empty button:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       [hidden] { display: none !important; }
       @media (max-width: 1000px) { .grid { grid-template-columns: repeat(2, minmax(0, 1fr)); } }
       @media (max-width: 760px) { .grid { gap: var(--w42-space-4); } .results-heading > span:last-child { display: none; } }
       @media (max-width: 480px) { .grid { grid-template-columns: 1fr; } }`,
      `${headless ? "" : `<div class="hero">${hint ? `<w42-pill-button class="corner" variant="glass" title="${esc(hint)}" aria-label="Install from Git or folder">${symbol("square.and.arrow.down") || "Install…"}</w42-pill-button>` : ""}<h1>${esc(headline)}</h1><w42-search class="search"></w42-search></div>`}
       <section class="listing" aria-label="Plugins">
         <div class="results-heading"><span class="count" aria-live="polite"></span><span>Made for your way of working</span></div>
         <div class="grid" role="list"></div>
         <div class="empty" hidden><span aria-hidden="true">⌕</span><h2></h2><p>Try another name, publisher, workflow, or tool.</p><button type="button">Clear search</button></div>
       </section>`,
    );
    const statuses = this.statusMap();
    const grid = root.querySelector(".grid")!;
    const empty = root.querySelector<HTMLElement>(".empty")!;
    const counter = root.querySelector(".count")!;
    const field = root.querySelector<HTMLElement & { clear?: () => void; focus: () => void }>("w42-search");
    const fill = () => {
      grid.replaceChildren();
      const shown = searchPlugins(this.needle, all);
      for (const d of shown) {
        const card = document.createElement("w42-plugin-card") as HTMLElement & { data?: PluginPageData };
        card.setAttribute("role", "listitem");
        const status = statuses[d.plugin.id];
        if (status) card.setAttribute("status", status);
        card.data = d;
        grid.append(card);
      }
      const q = this.needle.trim();
      counter.textContent = `${shown.length} ${shown.length === 1 ? "plugin" : "plugins"}${q ? " found" : ""}`;
      empty.hidden = shown.length > 0;
      empty.querySelector("h2")!.textContent = `No plugins match '${q}'`;
    };
    fill();
    field?.addEventListener("w42-search", (e) => {
      this.needle = (e as CustomEvent<{ query: string }>).detail.query;
      fill();
    });
    empty.querySelector("button")!.addEventListener("click", () => {
      if (field) {
        field.clear?.();
        field.focus();
      } else this.emit("w42-clear");
    });
  }
}

define("w42-plugin-search", W42PluginSearch);
