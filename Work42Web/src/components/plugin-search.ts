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
  private query = "";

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
    if (headless) this.query = this.getAttribute("query") ?? "";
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
       .grid { padding: 0 var(--_pad, 0); margin-top: var(--w42-space-6); display: grid; grid-template-columns: repeat(auto-fill, minmax(280px, 1fr)); gap: var(--w42-space-3); }
       .empty { margin-top: var(--w42-space-6); color: var(--w42-text-secondary); }`,
      `${headless ? "" : `<div class="hero">${hint ? `<w42-pill-button class="corner" variant="glass" title="${esc(hint)}" aria-label="Install from Git or folder">${symbol("square.and.arrow.down") || "Install…"}</w42-pill-button>` : ""}<h1>${esc(headline)}</h1><w42-search class="search"></w42-search></div>`}
       <div class="grid" role="list"></div><p class="empty" hidden>No plugins match that search.</p>`,
    );
    const statuses = this.statusMap();
    const grid = root.querySelector(".grid")!;
    const empty = root.querySelector<HTMLElement>(".empty")!;
    const fill = () => {
      grid.replaceChildren();
      const shown = searchPlugins(this.query, all);
      for (const d of shown) {
        const card = document.createElement("w42-plugin-card") as HTMLElement & { data?: PluginPageData };
        card.setAttribute("role", "listitem");
        const status = statuses[d.plugin.id];
        if (status) card.setAttribute("status", status);
        card.data = d;
        grid.append(card);
      }
      empty.hidden = shown.length > 0;
    };
    fill();
    root.querySelector("w42-search")?.addEventListener("w42-search", (e) => {
      this.query = (e as CustomEvent<{ query: string }>).detail.query;
      fill();
    });
  }
}

define("w42-plugin-search", W42PluginSearch);
