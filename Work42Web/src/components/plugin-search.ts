import { define, render } from "../define";
import type { PluginPageData } from "../plugin-page-data";
import { esc } from "../util";
import { DataElement, headingCss } from "./base";

/**
 * `<w42-plugin-search>`: the marketplace home. A photo hero with the search field inside it, then the plugin cards.
 *
 * `data` is an array of `PluginPageData`. Attributes: `photo` (hero image URL), `headline`, `statuses` (JSON object of
 * plugin id -> `installed` | `update`, used by the app to show Installed/Update on the cards).
 * Fires `w42-open` with `{ id }` when a card is chosen.
 */
export class W42PluginSearch extends DataElement<PluginPageData[]> {
  static observedAttributes = ["photo", "headline", "statuses"];
  private query = "";

  attributeChangedCallback(): void {
    if (this.isConnected) this.paint();
  }

  private statuses(): Record<string, string> {
    try {
      return JSON.parse(this.getAttribute("statuses") ?? "{}") as Record<string, string>;
    } catch {
      return {};
    }
  }

  private accepts(d: PluginPageData): boolean {
    const q = this.query.trim().toLowerCase();
    if (!q) return true;
    const hay = [d.plugin.name, d.plugin.id, d.plugin.tagline, d.plugin.description, d.publisher?.displayName ?? "", ...d.plugin.keywords]
      .join(" ")
      .toLowerCase();
    return q.split(/\s+/).every((word) => hay.includes(word));
  }

  protected paint(): void {
    const all = this.data ?? [];
    const photo = this.getAttribute("photo");
    const headline = this.getAttribute("headline") ?? "Plugins for the way you work.";
    const root = render(
      this,
      `:host { display: block; color: var(--w42-text-primary); font-family: var(--w42-font-sans); }
       ${headingCss}
       .hero { position: relative; display: flex; flex-direction: column; justify-content: flex-end; gap: var(--w42-space-4);
               min-height: 260px; padding: var(--w42-space-8) var(--w42-space-6); border-radius: var(--w42-radius-window); overflow: hidden;
               background: var(--w42-elevated) ${photo ? `url("${esc(photo)}") center / cover` : ""}; }
       .hero::after { content: ""; position: absolute; inset: 0; background: var(--w42-glass-tint); pointer-events: none; }
       .hero > * { position: relative; z-index: 1; }
       h1 { margin: 0; font-size: var(--w42-font-size-display); letter-spacing: var(--w42-letter-spacing-display); color: var(--w42-capsule-fg); }
       .search { max-width: 520px; }
       .grid { margin-top: var(--w42-space-6); display: grid; grid-template-columns: repeat(auto-fill, minmax(280px, 1fr)); gap: var(--w42-space-3); }
       .empty { margin-top: var(--w42-space-6); color: var(--w42-text-secondary); }`,
      `<div class="hero"><h1>${esc(headline)}</h1><w42-search class="search"></w42-search></div>
       <div class="grid" role="list"></div><p class="empty" hidden>No plugins match that search.</p>`,
    );
    const statuses = this.statuses();
    const grid = root.querySelector(".grid")!;
    const empty = root.querySelector<HTMLElement>(".empty")!;
    const fill = () => {
      grid.replaceChildren();
      const shown = all.filter((d) => this.accepts(d));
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
    root.querySelector("w42-search")!.addEventListener("w42-search", (e) => {
      this.query = (e as CustomEvent<{ query: string }>).detail.query;
      fill();
    });
  }
}

define("w42-plugin-search", W42PluginSearch);
