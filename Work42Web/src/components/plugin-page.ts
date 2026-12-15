import { define, render } from "../define";
import type { PluginPageData } from "../plugin-page-data";
import { esc, symbol } from "../util";
import { DataElement, headingCss } from "./base";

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
  static observedAttributes = ["view", "install-label", "status", "remix", "removable"];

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
    const status = this.getAttribute("status");
    const label = this.getAttribute("install-label") ?? (status === "installed" ? "Installed" : status === "update" ? "Update" : "Get");
    const root = render(
      this,
      `:host { display: block; color: var(--w42-text-primary); font-family: var(--w42-font-sans); font-size: var(--w42-font-size-body);
               line-height: var(--w42-line-height-body); }
       ${headingCss}
       .stack > * + * { margin-top: var(--w42-space-6); }
       .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(260px, 1fr)); gap: var(--w42-space-3); }
       .sessions > * + * { margin-top: var(--w42-space-8); padding-top: var(--w42-space-6); border-top: 1px solid var(--w42-separator); }
       p.lead { font-size: var(--w42-font-size-title); color: var(--w42-text-secondary); max-width: 62ch; }`,
      `<div class="stack">
         ${view === null || view === "overview" ? `<w42-plugin-header></w42-plugin-header>` : ""}
         ${show("overview") ? `<w42-facts-strip></w42-facts-strip>` : ""}
         ${show("overview") && d.plugin.media.length ? `<w42-media-rail></w42-media-rail>` : ""}
         ${show("overview") && d.plugin.description ? `<section><h2>About</h2><p class="lead">${esc(d.plugin.description)}</p></section>` : ""}
         ${show("sessions") && d.sessions.length ? `<section id="sessions"><h2>Session types</h2><w42-session-nav></w42-session-nav>
             <div class="sessions">${d.sessions.map((s) => `<w42-session-section id="session-${esc(s.id)}" data-id="${esc(s.id)}"></w42-session-section>`).join("")}</div></section>` : ""}
         ${show("widgets") && d.widgets.length ? `<section id="widgets"><h2>Widgets</h2><div class="grid">${d.widgets
             .map((w) => `<w42-card><div style="display:flex;gap:var(--w42-space-2);align-items:center">${symbol(w.icon ?? "rectangle.on.rectangle")}<h3>${esc(w.title)}</h3></div><p class="muted">${esc(w.description ?? "")}</p>
                 ${w.actions.length ? `<p class="meta">${esc(w.actions.map((a) => a.title).join(" · "))}</p>` : ""}</w42-card>`)
             .join("")}</div></section>` : ""}
         ${show("skills") && d.skills.length ? `<section id="skills"><h2>Skills</h2><div class="grid" data-skills></div></section>` : ""}
         ${show("mcps") && d.mcps.length ? `<section id="mcps"><h2>MCP servers</h2><div class="grid" data-mcps></div></section>` : ""}
         ${show("about") ? `<section id="about"><h2>Details</h2><w42-info-grid${view === "permissions" ? ' only="permissions"' : ""}></w42-info-grid>
             ${d.versions.length ? `<h3>Versions</h3>${d.versions.map((v) => `<p><strong>${esc(v.version)}</strong> <span class="meta">${esc([v.date, v.size].filter(Boolean).join(" · "))}</span>${v.notes ? `<br><span class="muted">${esc(v.notes)}</span>` : ""}</p>`).join("")}` : ""}</section>` : ""}
       </div>`,
    );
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
        remix.setAttribute("variant", "glass");
        remix.textContent = "Remix";
        remix.title = "Start a session that builds on this plugin";
        remix.addEventListener("click", () => this.emit("w42-remix", { id: d.plugin.id }));
        header.append(remix);
      }
      if (this.hasAttribute("removable")) {
        const remove = document.createElement("w42-pill-button");
        remove.setAttribute("slot", "actions");
        remove.setAttribute("variant", "glass");
        remove.setAttribute("aria-label", `Remove ${d.plugin.name}`);
        remove.title = `work42 plugin remove ${d.plugin.id}`;
        remove.innerHTML = symbol("trash") || "Remove";
        remove.addEventListener("click", () => this.emit("w42-remove", { id: d.plugin.id }));
        header.append(remove);
      }
    }
    bind("w42-facts-strip", d);
    bind("w42-media-rail", d.plugin.media);
    bind("w42-info-grid", d);
    bind("w42-session-nav", d.sessions);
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
    root.querySelector("w42-session-nav")?.addEventListener("w42-jump", (e) => {
      const id = (e as CustomEvent<{ id: string }>).detail.id;
      root.getElementById(`session-${id}`)?.scrollIntoView?.({ behavior: "smooth", block: "start" });
    });
  }
}

define("w42-plugin-page", W42PluginPage);
