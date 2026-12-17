import { define, render } from "../define";
import { importablePieces } from "../plugin-page-data";
import type { NeedCard, PluginPageData } from "../plugin-page-data";
import { esc, scrollBehavior, symbol, widgetGlyph } from "../util";
import { DataElement, headingCss } from "./base";
import { placedWidgets } from "./layout";
import "./information";
import "./skill-sheet";

// The widget's tabs are `workflow`, `layout`, `skills` (skills and MCP servers) and `permissions`; the rest are sections of the web page.
export const pageViews = ["overview", "sessions", "widgets", "skills", "mcps", "about", "workflow", "layout", "permissions"] as const;
export type PageView = (typeof pageViews)[number];

type Bindable = HTMLElement & { data?: unknown };

/**
 * `<w42-plugin-page>`: the whole plugin page from one `PluginPageData`.
 *
 * Attributes: `view` (one of `pageViews`; the widget shows one view at a time, the web page shows all of them when it is
 * missing), `status` (`installed` | `update`), `remix` (adds a Remix button, fires `w42-remix`) and `removable` (adds a small
 * remove icon whose tooltip is the CLI command, fires `w42-remove`). Fires `w42-install` when the install button is used.
 */
export class W42PluginPage extends DataElement<PluginPageData> {
  static observedAttributes = ["view", "install-label", "status", "remix", "removable", "import-into"];

  private needCards: NeedCard[] = [];

  /** The plugins this one needs, resolved by the host (see `NeedCard`). Empty hides the section. */
  get needs(): NeedCard[] {
    return this.needCards;
  }

  set needs(next: NeedCard[]) {
    this.needCards = next ?? [];
    if (this.isConnected && this.data) this.paint();
  }

  attributeChangedCallback(): void {
    if (this.isConnected) this.paint();
  }

  get view(): PageView | null {
    const v = this.getAttribute("view");
    return (pageViews as readonly string[]).includes(v ?? "") ? (v as PageView) : null;
  }

  protected paint(): void {
    const d = this.data;
    if (!d) return;
    const view = this.view;
    const show = (v: PageView) =>
      view === null ||
      view === v ||
      (v === "sessions" && (view === "workflow" || view === "layout")) ||
      (v === "mcps" && view === "skills") ||
      (v === "about" && view === "permissions");
    const sessions = [...d.sessions].sort((a, b) => (a.sortOrder ?? 0) - (b.sortOrder ?? 0));
    const partLabels: [string, string][] = [
      ["workflow", "Workflow"],
      ["layout", "Layout &amp; widgets"],
      ["capabilities", "Skills &amp; MCPs"],
    ];
    // Widgets that no session type's layout places: the page lists them under "Also included".
    const placed = placedWidgets(sessions);
    const also = d.widgets.filter((w) => !placed.has(`widget:${w.id}`));
    const needs = this.needCards;
    const needTile = (n: NeedCard) => {
      const inner = n.iconURL
        ? `<img src="${esc(n.iconURL)}" alt="">`
        : symbol(n.icon ?? "puzzle") || esc(n.name.trim().charAt(0).toUpperCase());
      return `<span class="ntile"${n.color ? ` style="--_c:${esc(n.color)}"` : ""} aria-hidden="true">${inner}</span>`;
    };
    const needStatus = (n: NeedCard) =>
      n.missing
        ? `<span class="nstatus warn">Not in the catalog</span>`
        : n.status === "installed" || n.status === "builtin"
          ? `<span class="nstatus have">${n.status === "builtin" ? "Built in" : "Installed"}</span>`
          : n.status === "update"
            ? `<span class="nstatus adds">Update available</span>`
            : this.hasAttribute("app") ? `<span class="nstatus adds">Installs with ${esc(d.plugin.name)}</span>` : "";
    const needsSection = needs.length
      ? `<section id="needs" class="needs"><div class="needs-head"><h2>Needs</h2><span class="label">${needs.length} ${needs.length === 1 ? "plugin" : "plugins"} · installed with ${esc(d.plugin.name)}</span></div>
           <p class="needs-lead">${esc(d.plugin.name)} builds on ${needs.length === 1 ? "this plugin" : "these plugins"}. Getting it installs ${needs.length === 1 ? "it" : "them"} too, and ${needs.length === 1 ? "it stays" : "they stay"} while ${esc(d.plugin.name)} is installed. Each is its own plugin, with its own page, publisher and updates.</p>
           <div class="needs-grid">${needs
             .map((n) => {
               const adds = [...n.widgetTitles.slice(0, 3).map((t) => `Widget · ${t}`), ...(n.widgetTitles.length > 3 ? [`+${n.widgetTitles.length - 3} more`] : []), ...n.sessionNames.slice(0, 2).map((t) => `Session · ${t}`)];
               return `<article class="ncard"><header>${needTile(n)}<div class="nname"><h3>${esc(n.name)}</h3><span class="meta">${esc([n.publisher, n.version].filter(Boolean).join(" · "))}</span></div>${needStatus(n)}</header>
                 ${n.tagline ? `<p class="ntag">${esc(n.tagline)}</p>` : ""}
                 ${adds.length ? `<div class="nadds"><span class="label">What it adds</span><div class="nchips">${adds.map((a) => `<span class="nchip">${esc(a)}</span>`).join("")}</div></div>` : ""}
                 ${n.missing ? "" : `<button type="button" class="nlink" data-need="${esc(n.id)}">View ${esc(n.name)} ↗</button>`}</article>`;
             })
             .join("")}</div></section>`
      : "";
    // Credit for the plugins this one copied pieces from. A link to each original, never an install.
    const builtFrom = d.builtFrom ?? [];
    const builtSection = builtFrom.length
      ? `<section id="built-from" class="built"><div class="needs-head"><h2>Built from</h2><span class="label">${builtFrom.length} ${builtFrom.length === 1 ? "plugin" : "plugins"} · credit only</span></div>
           <p class="needs-lead">${esc(d.plugin.name)} started from pieces of ${builtFrom.length === 1 ? "this plugin" : "these plugins"} and ships them as its own. They are part of ${esc(d.plugin.name)}: getting it installs nothing else, and the originals update on their own.</p>
           <div class="built-list">${builtFrom
             .map(
               (b) => `<article class="bitem"><div class="bhead"><button type="button" class="nlink" data-source="${esc(b.source)}">${esc(b.source)} ↗</button><span class="meta">${esc(b.version)}</span>${
                 b.edited ? `<span class="nstatus adds" title="${esc(d.plugin.name)} changed what it copied">Edited</span>` : ""
               }</div><div class="nchips">${b.pieces.map((p) => `<span class="nchip">${esc(p)}</span>`).join("")}</div></article>`,
             )
             .join("")}</div></section>`
      : "";
    const status = this.getAttribute("status");
    const label =this.getAttribute("install-label") ?? (status === "installed" ? "Installed" : status === "update" ? "Update" : "Get");
    const root = render(
      this,
      `:host { display: block; color: var(--w42-text-primary); font-family: var(--w42-font-sans); font-size: var(--w42-font-size-body);
               line-height: var(--w42-line-height-body); }
       ${headingCss}
       .stack > * + * { margin-top: var(--w42-space-6); }
       .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(260px, 1fr)); gap: var(--w42-space-3); }
       .sessions > * + * { margin-top: var(--w42-space-8); padding-top: var(--w42-space-6); border-top: 1px solid var(--w42-separator); }
       p.lead { font-size: var(--w42-font-size-title); color: var(--w42-text-secondary); max-width: 62ch; }
       .desc p { font-size: var(--w42-font-size-body); line-height: 1.8; color: var(--w42-text-secondary); max-width: 866px; }
       section > h2 { font-size: var(--w42-font-size-heading); font-weight: var(--w42-weight-section); letter-spacing: -0.03em; }
       w42-session-section { scroll-margin-top: 96px; }
       .band { margin-top: var(--w42-space-10); }
       .band.info { border-top: 1px solid var(--w42-separator); padding-top: var(--w42-space-8); margin-top: var(--w42-space-10); }
       .fulldesc { max-width: 850px; margin: var(--w42-space-3) 0 var(--w42-space-4); font-size: 14px; line-height: 1.8; color: var(--w42-text-secondary); }
       #about w42-disclosure { border-bottom: 1px solid var(--w42-separator); }
       .allskills { margin-top: var(--w42-space-4); }
       .allskills button, .wcap .chip { all: unset; cursor: pointer; color: var(--w42-accent-fg); font-size: var(--w42-font-size-body); }
       .allskills button:hover { text-decoration: underline; }
       .allskills button:focus-visible, .wcap .chip:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       .also { border-top: 1px solid var(--w42-separator); padding-top: var(--w42-space-8); margin-top: var(--w42-space-10); }
       .also-grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: var(--w42-space-6); margin-top: var(--w42-space-6); }
       .wcard { min-width: 0; overflow: hidden; border: 1px solid var(--w42-separator); border-radius: var(--w42-radius-panel); background: var(--w42-surface); }
       .wmedia { aspect-ratio: 16 / 9; padding: var(--w42-space-4) var(--w42-space-4) 0; background: var(--w42-elevated); overflow: hidden; }
       .wmedia img { display: block; width: 100%; border-radius: 6px 6px 0 0; box-shadow: 0 4px 16px var(--w42-separator); }
       .wbody { padding: var(--w42-space-5); }
       .whead { display: flex; align-items: center; gap: var(--w42-space-3); }
       .wicon { display: inline-grid; place-items: center; width: 36px; height: 36px; flex: none; border-radius: 10px; background: var(--w42-elevated); border: 1px solid var(--w42-separator); color: var(--w42-accent-fg); }
       .whead h3 { font-size: 21px; font-weight: 400; letter-spacing: -0.025em; }
       .wdesc { margin: 16px 0 12px; font-size: 13px; line-height: 1.65; color: var(--w42-text-secondary); }
       .win { margin: 0 0 20px; font-size: var(--w42-font-size-meta); color: var(--w42-text-tertiary); } .win span { color: var(--w42-text-primary); }
       .wcap { margin-top: var(--w42-space-4); padding-top: var(--w42-space-4); border-top: 1px solid var(--w42-separator); }
       .wcap h4 { margin: 0 0 10px; font-size: var(--w42-font-size-meta); font-weight: 500; color: var(--w42-text-tertiary); }
       .wcap .chip { margin-right: 10px; font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); }
       .wmcp { margin: 0 0 12px; font-size: var(--w42-font-size-small); line-height: 1.6; color: var(--w42-text-secondary); } .wmcp strong { color: var(--w42-text-primary); font-weight: 500; }
       .none { font-size: var(--w42-font-size-small); color: var(--w42-text-tertiary); }
       @media (max-width: 600px) { .also-grid { grid-template-columns: 1fr; } }
       .needs { border-top: 1px solid var(--w42-separator); padding-top: var(--w42-space-8); margin-top: var(--w42-space-10); scroll-margin-top: 96px; }
       .needs-head { display: flex; justify-content: space-between; align-items: baseline; gap: var(--w42-space-4); }
       .needs-lead { max-width: 720px; margin: 0 0 var(--w42-space-6); font-size: var(--w42-font-size-small); line-height: 1.6; color: var(--w42-text-secondary); }
       .needs-grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: var(--w42-space-6); }
       .ncard { display: flex; flex-direction: column; gap: 14px; min-width: 0; padding: 20px 22px; border: 1px solid var(--w42-separator); border-radius: var(--w42-radius-panel);
                background: var(--w42-surface); transition: border-color var(--w42-motion-fast); }
       .ncard:hover { border-color: var(--w42-listing-hover-border); }
       .ncard header { display: flex; align-items: center; gap: var(--w42-space-3); }
       .ntile { display: inline-grid; place-items: center; width: 44px; height: 44px; flex: none; overflow: hidden; border-radius: 11px; background: var(--_c, var(--w42-accent)); color: var(--w42-on-accent); font-size: 19px; font-weight: 650; }
       .ntile img { display: block; width: 100%; height: 100%; object-fit: cover; }
       .nname { min-width: 0; } .nname h3 { font-size: 21px; font-weight: 400; letter-spacing: -0.025em; line-height: 1.2; } .nname .meta { font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); }
       .nstatus { margin-left: auto; flex: none; border-radius: 5px; padding: 5px 8px; font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); white-space: nowrap; border: 1px solid var(--w42-separator); color: var(--w42-text-secondary); }
       .nstatus.have { color: var(--w42-success); border-color: color-mix(in srgb, var(--w42-success) 30%, transparent); background: color-mix(in srgb, var(--w42-success) 9%, transparent); }
       .nstatus.adds { color: var(--w42-accent-fg); border-color: color-mix(in srgb, var(--w42-accent) 30%, transparent); background: color-mix(in srgb, var(--w42-accent) 9%, transparent); }
       .nstatus.warn { color: var(--w42-danger); border-color: color-mix(in srgb, var(--w42-danger) 30%, transparent); }
       .ntag { font-size: 13.5px; line-height: 1.6; color: var(--w42-text-secondary); }
       .nadds { padding-top: 12px; border-top: 1px solid var(--w42-separator); } .nadds .label { display: block; margin-bottom: 8px; }
       .nchips { display: flex; flex-wrap: wrap; gap: 6px; }
       .nchip { border: 1px solid var(--w42-separator); border-radius: 5px; padding: 5px 8px; font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); color: var(--w42-text-secondary); }
       .nlink { all: unset; cursor: pointer; margin-top: auto; font-size: var(--w42-font-size-body); color: var(--w42-accent-fg); }
       .nlink:hover { text-decoration: underline; } .nlink:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       .built { border-top: 1px solid var(--w42-separator); padding-top: var(--w42-space-8); margin-top: var(--w42-space-10); scroll-margin-top: 96px; }
       .built-list { display: grid; gap: var(--w42-space-4); }
       .bitem { display: flex; flex-direction: column; gap: 12px; padding: 16px 20px; border: 1px solid var(--w42-separator); border-radius: var(--w42-radius-panel); background: var(--w42-surface); }
       .bhead { display: flex; align-items: center; gap: var(--w42-space-3); } .bhead .nlink { margin-top: 0; font-size: 17px; } .bhead .meta { font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); }
       .bhead .nstatus { margin-left: auto; }
       @media (max-width: 760px) { .needs-grid { grid-template-columns: 1fr; } }
       @media (prefers-reduced-motion: reduce) { .ncard { transition: none; } }
       .sentinel { height: 1px; margin-top: 0; }
       .bar { position: sticky; top: 0; z-index: 105; display: flex; align-items: center; justify-content: space-between; gap: var(--w42-space-4);
              padding: var(--w42-space-4) 0; background: var(--w42-backdrop); isolation: isolate; margin-top: var(--w42-space-4); }
       .bar::before { content: ""; position: absolute; inset: 0; left: 50%; width: 100vw; transform: translateX(-50%); background: var(--w42-backdrop); z-index: -1; }
       .bar.pinned::before { border-bottom: 1px solid var(--w42-separator); }
       .seg { display: flex; gap: 4px; padding: 4px; border-radius: var(--w42-radius-panel); background: var(--w42-elevated); min-width: 0; }
       .seg button { all: unset; cursor: pointer; box-sizing: border-box; padding: 10px 16px; border-radius: 9px; font-size: 13px; font-weight: 600; line-height: 20px;
                     white-space: nowrap; color: var(--w42-text-secondary); transition: color var(--w42-motion-fast), background var(--w42-motion-fast); }
       .seg button:hover { color: var(--w42-text-primary); }
       .seg button[aria-current="location"] { background: var(--w42-surface); color: var(--w42-text-primary); box-shadow: 0 1px 4px var(--w42-separator); }
       .seg button:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       @media (max-width: 760px) { .bar { flex-direction: column; align-items: stretch; gap: var(--w42-space-2); padding: var(--w42-space-3) 0; }
         .seg { width: 100%; } .seg button { flex: 1; padding: 8px 6px; font-size: 12px; } }
       @media (prefers-reduced-motion: reduce) { .seg button { transition: none; } }`,
      `<div class="stack">
         ${view === null || view === "overview" ? `<w42-plugin-header></w42-plugin-header>` : ""}
         ${show("overview") ? `<w42-facts-strip></w42-facts-strip>` : ""}
         ${show("overview") && d.plugin.media.length ? `<w42-media-rail name="${esc(d.plugin.name)}"></w42-media-rail>` : ""}
         ${show("overview") && d.plugin.description ? `<section id="overview" class="desc"><h2>Description</h2><p>${esc(d.plugin.description)}</p></section>` : ""}
         ${show("sessions") && d.sessions.length ? `<section id="sessions"><h2>Sessions</h2>
             ${view === null ? `<div class="sentinel" aria-hidden="true"></div><div class="bar"><nav class="seg" data-pick aria-label="Session types">${sessions
               .map((s) => `<button type="button" data-session="${esc(s.id)}">${esc(s.name)}</button>`)
               .join("")}</nav><nav class="seg" data-parts aria-label="Session sections">${partLabels
               .map(([key, text]) => `<button type="button" data-part="${key}">${text}</button>`)
               .join("")}</nav></div>` : ""}
             <div class="sessions">${sessions.map((s) => `<w42-session-section id="session-${esc(s.id)}" data-id="${esc(s.id)}"></w42-session-section>`).join("")}</div></section>` : ""}
         ${view === null ? needsSection + builtSection : ""}
         ${view === null && d.skills.length ? `<p class="allskills"><button type="button" data-all-skills>All ${d.skills.length} skill files ↗</button></p>` : ""}
         ${view === null && also.length ? `<section id="widgets" class="also"><h2>Also included</h2><div class="also-grid">${also
             .map((w) => {
               const media = w.media.find((m) => m.type === "image") ?? w.media[0];
               const owners = sessions.filter((s) => s.widgets.includes(w.id)).map((s) => s.name);
               const servers = w.mcps.map((id) => d.mcps.find((m) => m.id === id)).filter((m): m is NonNullable<typeof m> => !!m);
               return `<article class="wcard">${media?.type === "image" ? `<div class="wmedia"><img src="${esc(media.url)}" alt="${esc(media.alt ?? "")}" loading="lazy"></div>` : ""}
                 <div class="wbody"><div class="whead"><span class="wicon" aria-hidden="true">${widgetGlyph(w, "layers") || esc(w.title.trim().charAt(0).toUpperCase())}</span><h3>${esc(w.title)}</h3></div>
                 ${w.description ? `<p class="wdesc">${esc(w.description)}</p>` : ""}${owners.length ? `<p class="win"><span>In:</span> ${esc(owners.join(" · "))}</p>` : ""}
                 <div class="wcap"><h4>Widget skills</h4>${w.skills.length ? w.skills.map((n) => `<button type="button" class="chip" data-skill="${esc(n)}">${esc(n)}</button>`).join("") : `<span class="none">None</span>`}</div>
                 <div class="wcap"><h4>Widget MCPs</h4>${servers.length ? servers.map((m) => `<p class="wmcp"><strong>${esc(m.title)}</strong><br>${esc(m.description)}</p>`).join("") : `<span class="none">None</span>`}</div></div></article>`;
             })
             .join("")}</div></section>` : ""}
         ${view !== null && show("widgets") && d.widgets.length ? `<section id="widgets"><h2>Widgets</h2><div class="grid">${d.widgets
             .map((w) => `<w42-card><div style="display:flex;gap:var(--w42-space-2);align-items:center">${widgetGlyph(w, "layers")}<h3>${esc(w.title)}</h3></div><p class="muted">${esc(w.description ?? "")}</p>
                 ${w.actions.length ? `<p class="meta">${esc(w.actions.map((a) => a.title).join(" · "))}</p>` : ""}</w42-card>`)
             .join("")}</div></section>` : ""}
         ${view !== null && show("skills") && d.skills.length ? `<section id="skills"><h2>Skills</h2><div class="grid" data-skills></div></section>` : ""}
         ${view !== null && show("mcps") && d.mcps.length ? `<section id="mcps"><h2>MCP servers</h2><div class="grid" data-mcps></div></section>` : ""}
         ${view === null ? `<section id="versions" class="band"><h2>What’s New</h2><w42-whats-new></w42-whats-new></section>
           ${d.plugin.readme || d.plugin.description ? `<section id="about"><w42-disclosure><span slot="summary">Full package description</span><p class="fulldesc">${esc(d.plugin.readme || d.plugin.description)}</p></w42-disclosure></section>` : ""}
           <section id="information" class="band info"><h2>Information</h2><w42-information></w42-information></section>` : ""}
         ${view !== null && show("about") ? `<section id="about"><h2>Details</h2><w42-info-grid${view === "permissions" ? ' only="permissions"' : ""}></w42-info-grid>
             ${d.versions.length ? `<h3>Versions</h3>${d.versions.map((v) => `<p><strong>${esc(v.version)}</strong> <span class="meta">${esc([v.date, v.size].filter(Boolean).join(" · "))}</span>${v.notes ? `<br><span class="muted">${esc(v.notes)}</span>` : ""}</p>`).join("")}` : ""}</section>` : ""}
       </div>${view === null && d.skills.length ? `<w42-skill-sheet></w42-skill-sheet>` : ""}`,
    );
    const sheet = root.querySelector("w42-skill-sheet") as (HTMLElement & { data?: PluginPageData; open(name?: string): void }) | null;
    if (sheet) {
      sheet.data = d;
      root.addEventListener("w42-skill", (e) => sheet.open((e as CustomEvent<{ name: string }>).detail.name));
      root.querySelector("[data-all-skills]")?.addEventListener("click", () => sheet.open());
      root.querySelectorAll<HTMLElement>(".wcap [data-skill]").forEach((b) => b.addEventListener("click", () => sheet.open(b.dataset.skill)));
    }
    const bind = (selector: string, value: unknown) => {
      const el = root.querySelector<Bindable>(selector);
      if (el) el.data = value;
    };
    const header = root.querySelector<Bindable>("w42-plugin-header");
    if (header) {
      header.data = d;
      const button = document.createElement("w42-pill-button");
      button.setAttribute("slot", "actions");
      button.setAttribute("variant", status === "installed" ? "secondary" : "primary");
      if (status === "installed") button.setAttribute("disabled", "");
      button.textContent = label;
      button.title = `work42 plugin install ${d.plugin.id}`;
      button.addEventListener("click", () => this.emit("w42-install", { id: d.plugin.id }));
      header.append(button);
      if (this.hasAttribute("remix")) {
        const remix = document.createElement("w42-pill-button");
        remix.setAttribute("slot", "actions");
        remix.setAttribute("variant", "neutral");
        remix.textContent = "Remix";
        remix.title = "Start a session that builds on this plugin";
        remix.addEventListener("click", () => this.emit("w42-remix", { id: d.plugin.id }));
        header.append(remix);
      }
      // Copy pieces of this plugin into one of your own (`work42 plugin import`); only where the host can start that (the app).
      if (this.hasAttribute("import-into") && importablePieces(d).length) {
        const importInto = document.createElement("w42-pill-button");
        importInto.setAttribute("slot", "actions");
        importInto.setAttribute("variant", "neutral");
        importInto.textContent = "Import into…";
        importInto.title = `Copy pieces of ${d.plugin.name} into one of your plugins`;
        importInto.addEventListener("click", () => this.emit("w42-import", { id: d.plugin.id, pieces: importablePieces(d) }));
        header.append(importInto);
      }
      if (this.hasAttribute("removable")) {
        const remove = document.createElement("w42-pill-button");
        remove.setAttribute("slot", "actions");
        remove.setAttribute("variant", "glass");
        remove.setAttribute("aria-label", `Remove ${d.plugin.name}`);
        remove.title = `work42 plugin remove ${d.plugin.id}`;
        remove.innerHTML = symbol("trash-2") || "Remove";
        remove.addEventListener("click", () => this.emit("w42-remove", { id: d.plugin.id }));
        header.append(remove);
      }
    }
    root.querySelectorAll<HTMLElement>("[data-need]").forEach((b) =>
      b.addEventListener("click", () => this.emit("w42-open", { id: b.dataset.need })),
    );
    root.querySelectorAll<HTMLElement>("[data-source]").forEach((b) =>
      b.addEventListener("click", () => this.emit("w42-open", { id: b.dataset.source })),
    );
    bind("w42-facts-strip", d);
    bind("w42-media-rail", d.plugin.media);
    bind("w42-info-grid", d);
    bind("w42-whats-new", d);
    bind("w42-information", d);
    root.querySelector("w42-media-rail")?.setAttribute("name", d.plugin.name);
    root.querySelectorAll<Bindable>("w42-session-section").forEach((el) => {
      const session = d.sessions.find((s) => s.id === el.dataset.id);
      if (session) {
        el.data = { session, data: d };
        if (view === "workflow" || view === "layout") el.setAttribute("only", view);
      }
    });
    const skills = root.querySelector("[data-skills]");
    d.skills.forEach((s) => {
      const el = document.createElement("w42-skill-card") as Bindable;
      el.data = s;
      skills?.append(el);
    });
    const mcps = root.querySelector("[data-mcps]");
    d.mcps.forEach((m) => {
      const el = document.createElement("w42-mcp-card") as Bindable;
      el.data = m;
      mcps?.append(el);
    });
    this.wireNavigation(root, sessions.map((s) => s.id));
  }

  /** The Sessions bar (pinned while the sessions scroll by) and the links in the hero and the facts strip that jump to sections. */
  private wireNavigation(root: ShadowRoot, ids: string[]): void {
    type Section = HTMLElement & { partElement?: (part: string | null) => HTMLElement };
    const sections = ids.map((id) => root.getElementById(`session-${id}`) as Section | null);
    let current = 0;
    let part: string | null = null;
    const bar = root.querySelector<HTMLElement>(".bar");
    const mark = () => {
      root.querySelectorAll<HTMLElement>("[data-pick] button").forEach((b, i) => {
        if (i === current) b.setAttribute("aria-current", "location");
        else b.removeAttribute("aria-current");
      });
      root.querySelectorAll<HTMLElement>("[data-parts] button").forEach((b) => {
        if (b.dataset.part === part) b.setAttribute("aria-current", "location");
        else b.removeAttribute("aria-current");
      });
    };
    const reveal = (el: Element | null | undefined) => el?.scrollIntoView?.({ behavior: scrollBehavior(), block: "start" });
    const toSession = (i: number, p: string | null) => {
      current = i;
      part = p;
      mark();
      reveal(sections[i]?.partElement?.(p) ?? sections[i]);
    };
    root.querySelectorAll<HTMLElement>("[data-pick] button").forEach((b, i) => b.addEventListener("click", () => toSession(i, null)));
    root.querySelectorAll<HTMLElement>("[data-parts] button").forEach((b) => b.addEventListener("click", () => toSession(current, b.dataset.part ?? null)));
    mark();

    const jump = (target: string) => {
      if (target === "sessions") return reveal(root.getElementById("sessions"));
      if (target === "needs") return reveal(root.getElementById("needs"));
      if (target === "widgets") return toSession(0, "layout");
      if (target === "skills") return toSession(0, "capabilities");
      reveal(root.getElementById("information") ?? root.getElementById("about"));
    };
    root.addEventListener("w42-jump", (e) => {
      const target = (e as CustomEvent<{ target?: string }>).detail?.target;
      if (target) jump(target);
    });

    // While the bar is stuck to the top the host (the site) can hide its own header: `w42-pinned` carries the state. The highlight
    // follows the part that is crossing the top third of the screen.
    if (typeof IntersectionObserver === "undefined" || !bar) return;
    const sentinel = root.querySelector(".sentinel");
    if (sentinel)
      new IntersectionObserver(([entry]) => {
        const pinned = !entry.isIntersecting && entry.boundingClientRect.top < 0;
        bar.classList.toggle("pinned", pinned);
        this.emit("w42-pinned", { pinned });
      }).observe(sentinel);
    const seen = new Map<Element, [number, string | null]>();
    const follow = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          const info = seen.get(entry.target);
          if (!info) continue;
          if (entry.isIntersecting) {
            current = info[0];
            part = info[1];
            mark();
          }
        }
      },
      { rootMargin: "-160px 0px -60% 0px" },
    );
    sections.forEach((s, i) => {
      if (!s) return;
      for (const p of (s as unknown as { parts?: () => string[] }).parts?.() ?? []) {
        const el = s.partElement?.(p);
        if (el) {
          seen.set(el, [i, p]);
          follow.observe(el);
        }
      }
    });
  }
}

define("w42-plugin-page", W42PluginPage);
