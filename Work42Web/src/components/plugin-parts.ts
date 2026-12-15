import { define, render } from "../define";
import type { McpPart, MediaItem, PluginPageData, SkillPart } from "../plugin-page-data";
import { cardSummary } from "../plugin-page-data";
import { count, esc, symbol } from "../util";
import { DataElement, headingCss } from "./base";

const tileCss = `
  .tile { flex: none; display: grid; place-items: center; width: var(--_size, 72px); height: var(--_size, 72px);
          border-radius: calc(var(--_size, 72px) * 0.225); background: var(--_c, var(--w42-accent)); color: white; /* the tile colour is the publisher's, in both themes */
          font-size: calc(var(--_size, 72px) * 0.46); box-shadow: var(--w42-glass-shadow); overflow: hidden; }
  .tile img { width: 100%; height: 100%; object-fit: cover; }
  .tile .initial { font-weight: 650; line-height: 1; }
  .tile w42-symbol { --w42-symbol-size: 1em; }
`;

function tile(plugin: { icon?: string; color?: string; iconURL?: string; name: string }, size?: number): string {
  const style = `${plugin.color ? `--_c:${esc(plugin.color)};` : ""}${size ? `--_size:${size}px;` : ""}`;
  const inner = plugin.iconURL
    ? `<img src="${esc(plugin.iconURL)}" alt="">`
    : symbol(plugin.icon ?? "puzzlepiece.extension") || `<span class="initial">${esc(plugin.name.trim().charAt(0).toUpperCase())}</span>`;
  return `<div class="tile" style="${style}" part="tile" aria-hidden="true">${inner}</div>`;
}

/** `<w42-plugin-header>`: icon, name, tagline and publisher. Buttons go in the `actions` slot. */
export class W42PluginHeader extends DataElement<PluginPageData> {
  protected paint(): void {
    const d = this.data;
    if (!d) return;
    const p = d.plugin;
    render(
      this,
      `:host { display: block; }
       ${headingCss} ${tileCss}
       header { display: flex; gap: var(--w42-space-5); align-items: center; }
       .body { flex: 1; min-width: 0; }
       h1 { margin: 0; font-weight: var(--w42-weight-display); font-size: var(--w42-font-size-display); letter-spacing: var(--w42-letter-spacing-display); color: var(--w42-text-primary); }
       .tag { margin-top: var(--w42-space-1); font-size: var(--w42-font-size-body); color: var(--w42-text-secondary); }
       .by { margin-top: var(--w42-space-2); display: flex; gap: var(--w42-space-2); align-items: center; }
       .actions { display: flex; gap: var(--w42-space-2); align-items: center; }`,
      `<header>${tile(p)}
         <div class="body"><h1>${esc(p.name)}</h1><p class="tag">${esc(p.tagline)}</p>
           <p class="by meta">${d.publisher ? `<span>${esc(d.publisher.displayName)}</span><span>·</span>` : ""}<span>v${esc(p.version)}</span></p></div>
         <div class="actions"><slot name="actions"></slot></div></header>`,
    );
  }
}

/** `<w42-facts-strip>`: what the plugin adds, as counts. */
export class W42FactsStrip extends DataElement<PluginPageData> {
  protected paint(): void {
    const d = this.data;
    if (!d) return;
    const facts: [string, string][] = [
      [String(d.sessions.length), d.sessions.length === 1 ? "session type" : "session types"],
      [String(d.widgets.length), d.widgets.length === 1 ? "widget" : "widgets"],
      [String(d.skills.length), d.skills.length === 1 ? "skill" : "skills"],
      [String(d.mcps.length), d.mcps.length === 1 ? "MCP server" : "MCP servers"],
    ];
    if (d.plugin.size) facts.push([d.plugin.size, "download"]);
    render(
      this,
      `:host { display: block; }
       ${headingCss}
       .strip { display: flex; flex-wrap: wrap; border: 1px solid var(--w42-card-border); border-radius: var(--w42-card-radius);
                background: var(--w42-card-bg); }
       .fact { flex: 1 1 110px; padding: var(--w42-card-pad-y) var(--w42-card-pad-x); }
       .fact + .fact { border-left: 1px solid var(--w42-separator); }
       .v { font-size: var(--w42-font-size-heading); font-weight: var(--w42-weight-heading); color: var(--w42-text-primary); }`,
      `<div class="strip">${facts.map(([v, l]) => `<div class="fact"><div class="v">${esc(v)}</div><div class="meta">${esc(l)}</div></div>`).join("")}</div>`,
    );
  }
}

/** `<w42-media-rail>`: screenshots and videos in a horizontal scroller. */
export class W42MediaRail extends DataElement<MediaItem[]> {
  protected paint(): void {
    const items = this.data ?? [];
    render(
      this,
      `:host { display: block; }
       ${headingCss}
       .rail { display: flex; gap: var(--w42-space-3); overflow-x: auto; scroll-snap-type: x proximity; padding-bottom: var(--w42-space-2); }
       figure { margin: 0; flex: none; scroll-snap-align: start; }
       img, video { display: block; height: 220px; max-width: 80vw; border-radius: var(--w42-card-radius); background: var(--w42-elevated);
                    border: 1px solid var(--w42-card-border); object-fit: cover; }
       figcaption { margin-top: var(--w42-space-1); }`,
      items.length
        ? `<div class="rail">${items
            .map((m) => {
              const media =
                m.type === "video"
                  ? `<video src="${esc(m.url)}" controls preload="metadata" aria-label="${esc(m.alt ?? "")}"></video>`
                  : `<img src="${esc(m.url)}" alt="${esc(m.alt ?? "")}" loading="lazy">`;
              return `<figure>${media}${m.caption ? `<figcaption class="meta">${esc(m.caption)}</figcaption>` : ""}</figure>`;
            })
            .join("")}</div>`
        : "",
    );
  }
}

/** `<w42-info-grid>`: version, size, runtime and the other facts a user checks before installing. */
export class W42InfoGrid extends DataElement<PluginPageData> {
  static observedAttributes = ["only"];

  attributeChangedCallback(): void {
    if (this.isConnected && this.data) this.paint();
  }

  protected paint(): void {
    const d = this.data;
    if (!d) return;
    const rows: [string, string][] = [["Version", d.plugin.version]];
    if (d.plugin.sdkVersion) rows.push(["Needs Work42 SDK", d.plugin.sdkVersion]);
    if (d.plugin.runtime) rows.push(["Runtime", d.plugin.runtime]);
    if (d.plugin.size) rows.push(["Size", d.plugin.size]);
    if (d.plugin.requires.length) rows.push(["Requires", d.plugin.requires.join(", ")]);
    if (d.plugin.keywords.length) rows.push(["Keywords", d.plugin.keywords.join(", ")]);
    if (d.publisher) rows.push(["Publisher", d.publisher.displayName]);
    if (d.plugin.repository) rows.push(["Source", d.plugin.repository]);
    const perms = d.permissions.length
      ? `<h3>Permissions</h3><ul>${d.permissions.map((p) => `<li><strong>${esc(p.name)}</strong> <span class="muted">${esc(p.reason)}</span></li>`).join("")}</ul>`
      : "";
    const files = d.fileAccess.length
      ? `<h3>Files</h3><ul>${d.fileAccess.map((f) => `<li><span class="mono">${esc(f.path)}</span> <span class="meta">${esc(f.mode)}</span>${f.reason ? ` <span class="muted">${esc(f.reason)}</span>` : ""}</li>`).join("")}</ul>`
      : "";
    render(
      this,
      `:host { display: block; }
       ${headingCss}
       dl { display: grid; grid-template-columns: max-content 1fr; gap: var(--w42-space-2) var(--w42-space-5); margin: 0 0 var(--w42-space-4); }
       dt { color: var(--w42-text-tertiary); } dd { margin: 0; color: var(--w42-text-primary); overflow-wrap: anywhere; }
       ul { margin: var(--w42-space-2) 0 var(--w42-space-4); padding-left: var(--w42-space-5); }
       li { margin-bottom: var(--w42-space-1); }`,
      // `only="permissions"`: the widget's Permissions tab leaves out the version table.
      `${this.getAttribute("only") === "permissions" ? "" : `<dl>${rows.map(([k, v]) => `<dt>${esc(k)}</dt><dd>${esc(v)}</dd>`).join("")}</dl>`}${perms}${files}`,
    );
  }
}

/** `<w42-skill-card>`: one skill; its body is a click away. */
export class W42SkillCard extends DataElement<SkillPart> {
  protected paint(): void {
    const s = this.data;
    if (!s) return;
    render(
      this,
      `:host { display: block; }
       ${headingCss}
       .head { display: flex; gap: var(--w42-space-2); align-items: center; }
       w42-symbol { color: var(--w42-accent-fg); }
       pre { margin: var(--w42-space-3) 0 0; white-space: pre-wrap; font-family: var(--w42-font-mono); font-size: var(--w42-font-size-small);
             color: var(--w42-text-secondary); max-height: 320px; overflow: auto; }`,
      `<w42-card><div class="head">${symbol("book")}<h3>${esc(s.name)}</h3></div>
         <p class="muted">${esc(s.description)}</p>
         <w42-disclosure><span slot="summary">Read the skill</span><pre>${esc(s.body)}</pre></w42-disclosure></w42-card>`,
    );
  }
}

/** `<w42-mcp-card>`: one MCP server and its tools. */
export class W42McpCard extends DataElement<McpPart> {
  protected paint(): void {
    const m = this.data;
    if (!m) return;
    render(
      this,
      `:host { display: block; }
       ${headingCss}
       .head { display: flex; gap: var(--w42-space-2); align-items: center; }
       w42-symbol { color: var(--w42-accent-fg); }
       ul { margin: var(--w42-space-2) 0 0; padding: 0; list-style: none; }
       li { padding: var(--w42-space-1) 0; border-top: 1px solid var(--w42-separator); }`,
      `<w42-card><div class="head">${symbol("server.rack")}<h3>${esc(m.title)}</h3>
           <w42-chip>${m.kind === "url" ? "Remote" : "Local"}</w42-chip></div>
         <p class="muted">${esc(m.description)}</p>
         ${m.url ? `<p class="meta mono">${esc(m.url)}</p>` : ""}
         ${
           m.tools.length
             ? `<w42-disclosure><span slot="summary">${esc(count(m.tools.length, "tool"))}</span><ul>${m.tools
                 .map((t) => `<li><span class="mono">${esc(t.name)}</span>${t.description ? ` <span class="muted">${esc(t.description)}</span>` : ""}</li>`)
                 .join("")}</ul></w42-disclosure>`
             : ""
         }</w42-card>`,
    );
  }
}

/**
 * `<w42-plugin-card>`: a search result. Fires `w42-open` with `{ id }`. `status` labels it: `installed`, `update`
 * (an update is available), `builtin`, `local` (installed from a folder or Git) or `private` (only its publisher sees it).
 */
export class W42PluginCard extends DataElement<PluginPageData> {
  static observedAttributes = ["status"];

  attributeChangedCallback(): void {
    if (this.isConnected) this.paint();
  }

  protected paint(): void {
    const d = this.data;
    if (!d) return;
    const c = cardSummary(d);
    const status = this.getAttribute("status");
    const statusChip: Record<string, string> = {
      installed: `<w42-chip tone="success">Installed</w42-chip>`,
      update: `<w42-chip tone="accent">Update available</w42-chip>`,
      builtin: `<w42-chip>Built-in</w42-chip>`,
      local: `<w42-chip>Local</w42-chip>`,
      private: `<w42-chip tone="warning">Private</w42-chip>`,
    };
    const summary = d.plugin.description || d.plugin.tagline;
    const rows = d.sessions
      .map((s) => {
        const names = (s.workflow?.stages ?? []).slice().sort((a, b) => a.ordinal - b.ordinal).map((st) => st.name);
        const strip = names.length
          ? `<span class="strip" aria-label="${esc(names.join(" → "))}" title="${esc(names.join(" → "))}">${names.map(() => "<i></i>").join("")}</span>`
          : "";
        return `<div class="workflow"><span>${esc(s.name)}</span>${strip}</div>`;
      })
      .join("");
    const root = render(
      this,
      `:host { display: block; }
       ${tileCss}
       .card { display: flex; flex-direction: column; box-sizing: border-box; height: 100%; min-width: 0; min-height: var(--w42-listing-min-height); padding: var(--w42-listing-pad);
               background: var(--w42-card-bg); border: 1px solid var(--w42-separator); border-radius: var(--w42-listing-radius); cursor: pointer; color: var(--w42-text-primary);
               font-family: var(--w42-font-sans); --_c: ${esc(d.plugin.color ?? "var(--w42-accent)")};
               transition: transform 180ms, box-shadow 180ms, border-color 180ms; }
       .card:hover { border-color: var(--w42-listing-hover-border); transform: translateY(calc(var(--w42-listing-lift) * -1)); box-shadow: var(--w42-listing-hover-shadow); }
       .card:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       .heading { display: flex; align-items: center; gap: var(--w42-space-4); }
       .heading .tile { --_size: var(--w42-listing-tile); border-radius: calc(var(--w42-listing-tile) / 4); box-shadow: var(--w42-listing-tile-shadow);
                        font-family: var(--w42-font-mono); font-size: calc(var(--w42-listing-tile) / 2); }
       h3 { margin: 0; font-size: var(--w42-font-size-title); line-height: 1.25; letter-spacing: -0.025em; font-weight: var(--w42-weight-title); color: var(--w42-text-primary); }
       .publisher { margin: var(--w42-space-1) 0 0; font-size: var(--w42-font-size-small); color: var(--w42-text-secondary); }
       .summary { margin: var(--w42-space-6) 0; min-height: 42px; font-size: 13px; line-height: 1.6; color: var(--w42-text-secondary); }
       .workflows { margin-top: auto; display: flex; flex-direction: column; gap: var(--w42-space-3); }
       .workflow { display: flex; align-items: center; justify-content: space-between; gap: var(--w42-space-2); font-size: var(--w42-font-size-small); }
       .strip { display: flex; flex: none; gap: 3px; }
       .strip i { display: block; width: 15px; height: 5px; border-radius: 3px; background: var(--_c); opacity: 0.55; }
       .strip i:last-child { opacity: 1; }
       .bottom { display: flex; align-items: center; justify-content: space-between; gap: var(--w42-space-2); margin-top: var(--w42-space-6); padding-top: var(--w42-space-4); border-top: 1px solid var(--w42-separator); }
       .counts { font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); color: var(--w42-text-tertiary); }
       .heading .tile .initial { font-weight: 400; }
       .end { display: flex; align-items: center; gap: var(--w42-space-2); }
       .get { border: 0; border-radius: var(--w42-pill-radius); padding: 6px 22px; font: inherit; font-size: 13px; font-weight: 500; cursor: pointer;
              background: color-mix(in srgb, var(--w42-accent) 13%, transparent); color: var(--w42-accent-fg); }
       .get:hover { background: color-mix(in srgb, var(--w42-accent) 24%, transparent); }
       .get:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       @media (prefers-reduced-motion: reduce) { .card { transition: none; } .card:hover { transform: none; } }
       @media (max-width: 480px) { .card { min-height: 288px; } }`,
      `<article class="card" role="link" tabindex="0" aria-label="View ${esc(c.name)}">
         <div class="heading">${tile(d.plugin, 56)}<div><h3>${esc(c.name)}</h3><p class="publisher">${esc(c.publisher)}</p></div></div>
         <p class="summary">${esc(summary)}</p>
         <div class="workflows">${rows}</div>
         <div class="bottom"><span class="counts">${esc(count(c.sessionCount, "session"))} · ${esc(count(c.widgetCount, "widget"))}</span>
           <span class="end">${status ? (statusChip[status] ?? "") : ""}<button class="get" type="button" aria-label="Get ${esc(c.name)}">Get</button></span></div>
       </article>`,
    );
    const open = () => this.emit("w42-open", { id: c.id });
    const card = root.querySelector<HTMLElement>(".card")!;
    card.addEventListener("click", (e) => {
      // Get is its own action; the rest of the card opens the plugin.
      if ((e.target as HTMLElement).closest(".get")) {
        this.emit("w42-get", { id: c.id });
        return;
      }
      open();
    });
    card.addEventListener("keydown", (e) => {
      if (e.target !== card) return;
      if ((e as KeyboardEvent).key === "Enter" || (e as KeyboardEvent).key === " ") {
        e.preventDefault();
        open();
      }
    });
  }
}

/** `<w42-search placeholder="…">`: the search field. Fires `w42-search` with `{ query }` as you type. */
export class W42Search extends HTMLElement {
  /** Empties the field and tells the host, as if the person had cleared it. */
  clear(): void {
    const input = this.shadowRoot?.querySelector("input");
    if (!input) return;
    input.value = "";
    input.dispatchEvent(new Event("input"));
  }

  /** Puts the cursor in the field. */
  focus(): void {
    this.shadowRoot?.querySelector("input")?.focus();
  }

  connectedCallback(): void {
    const root = render(
      this,
      `:host { display: block; }
       .box { display: flex; align-items: center; gap: var(--w42-space-2); height: calc(var(--w42-pill-height) + 8px);
              padding: 0 var(--w42-space-4); border-radius: var(--w42-pill-radius); color: var(--w42-text-secondary);
              background: var(--w42-glass-fill); -webkit-backdrop-filter: saturate(1.6) blur(20px); backdrop-filter: saturate(1.6) blur(20px);
              box-shadow: var(--w42-glass-shadow); border: 0.5px solid var(--w42-glass-stroke); }
       @supports not ((backdrop-filter: blur(1px)) or (-webkit-backdrop-filter: blur(1px))) { .box { background: var(--w42-surface); } }
       input { all: unset; flex: 1; font-size: var(--w42-font-size-body); color: var(--w42-text-primary); }
       input::placeholder { color: var(--w42-text-tertiary); }
       .box:focus-within { outline: 2px solid var(--w42-focus-ring); }`,
      `<label class="box">${symbol("magnifyingglass")}<input type="search" placeholder="${esc(this.getAttribute("placeholder") ?? "Search plugins")}" aria-label="Search plugins"></label>`,
    );
    root.querySelector("input")!.addEventListener("input", (e) => {
      this.dispatchEvent(new CustomEvent("w42-search", { detail: { query: (e.target as HTMLInputElement).value }, bubbles: true, composed: true }));
    });
  }
}

define("w42-plugin-header", W42PluginHeader);
define("w42-facts-strip", W42FactsStrip);
define("w42-media-rail", W42MediaRail);
define("w42-info-grid", W42InfoGrid);
define("w42-skill-card", W42SkillCard);
define("w42-mcp-card", W42McpCard);
define("w42-plugin-card", W42PluginCard);
define("w42-search", W42Search);
