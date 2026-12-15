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
    const sessions = [...d.sessions].sort((a, b) => (a.sortOrder ?? 0) - (b.sortOrder ?? 0));
    const partLabels: [string, string][] = [
      ["workflow", "Workflow"],
      ["layout", "Layout &amp; widgets"],
      ["capabilities", "Skills &amp; MCPs"],
    ];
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
       p.lead { font-size: var(--w42-font-size-title); color: var(--w42-text-secondary); max-width: 62ch; }
       .desc p { font-size: var(--w42-font-size-body); line-height: 1.8; color: var(--w42-text-secondary); max-width: 866px; }
       section > h2 { font-size: var(--w42-font-size-heading); }
       w42-session-section { scroll-margin-top: 96px; }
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
        remix.setAttribute("variant", "neutral");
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
    const reveal = (el: Element | null | undefined) => el?.scrollIntoView?.({ behavior: "smooth", block: "start" });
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
      if (target === "widgets") return toSession(0, "layout");
      if (target === "skills") return toSession(0, "capabilities");
      reveal(root.getElementById("about"));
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
