import { define, render } from "../define";
import type { LayoutNode, LayoutTab, PluginPageData, SessionPart, WidgetPart } from "../plugin-page-data";
import { esc, renderMarkdown, widgetGlyph } from "../util";
import { DataElement, headingCss } from "./base";

export interface SessionView {
  session: SessionPart;
  data: PluginPageData;
}

const builtIn: Record<string, [string, string]> = {
  chat: ["Chat", "bubble.left"],
  files: ["Files", "folder"],
  terminal: ["Terminal", "terminal"],
  editor: ["Editor", "doc.text"],
  browser: ["Browser", "globe"],
  artifacts: ["Artifacts", "square.stack.3d.up"],
};

/** The widget a layout item names (`widget:<id>`), or null for the app's own widgets (chat, files, terminal…). */
function widgetOf(item: string, data: PluginPageData): WidgetPart | null {
  return item.startsWith("widget:") ? (data.widgets.find((w) => w.id === item.slice("widget:".length)) ?? null) : null;
}

/** Every item a layout tree places. */
export function layoutItems(node: LayoutNode | null | undefined): string[] {
  if (!node) return [];
  return "leaf" in node ? [node.leaf] : node.split.children.flatMap(layoutItems);
}

/** The widgets of a session type that no tab of its layout places (the page lists those under "Also included" when no session places them). */
export function placedWidgets(sessions: SessionPart[]): Set<string> {
  const placed = new Set<string>();
  for (const s of sessions) {
    for (const tab of s.layout) {
      tab.openItems.forEach((i) => placed.add(i));
      layoutItems(tab.tree).forEach((i) => placed.add(i));
    }
  }
  return placed;
}

/**
 * `<w42-session-layout>`: a session type's tabs drawn as a window. Each tab is a `tab` of a `tablist` linked to a `tabpanel` that lays its
 * widgets out in their real proportions, each as a spec card (description, thumbnail, skills, MCP servers). `+ Widget` lists every widget
 * of the session type. Fires `w42-skill` with `{ name }` when a skill is chosen.
 */
export class W42SessionLayout extends DataElement<SessionView> {
  private tab = 0;
  private menuOpen = false;
  private outside?: (event: Event) => void;

  disconnectedCallback(): void {
    if (this.outside) document.removeEventListener("click", this.outside);
  }

  private tile(item: string, data: PluginPageData): string {
    const widget = widgetOf(item, data);
    const [builtInTitle, builtInIcon] = builtIn[item] ?? [item.replace(/^widget:/, ""), "square"];
    const title = widget?.title ?? builtInTitle;
    const glyph = widgetGlyph(widget ? { ...widget, icon: widget.icon ?? builtInIcon } : undefined, builtInIcon);
    const media = widget?.media.find((m) => m.type === "image") ?? widget?.media[0];
    // Skills and MCP servers come as small cards: the skill's own text (opening the reader for the whole file), the server's origin and tools.
    const skills = widget?.skills.length
      ? widget.skills
          .map((name) => {
            const s = data.skills.find((k) => k.name === name);
            return `<div class="sk"><button type="button" class="skill" data-skill="${esc(name)}">${esc(name)}</button>${s?.description ? `<p class="sd">${esc(s.description)}</p>` : ""}${
              s?.body ? `<div class="sb">${renderMarkdown(s.body)}</div>` : ""
            }</div>`;
          })
          .join("")
      : `<span class="none">None</span>`;
    const servers = widget?.mcps.length
      ? widget.mcps
          .map((id) => {
            const mcp = data.mcps.find((m) => m.id === id);
            return `<div class="sk"><div class="mhead"><strong>${esc(mcp?.title ?? id)}</strong>${
              mcp ? `<span class="badge">${mcp.kind === "url" ? "Remote server" : "Runs inside the plugin"}</span>` : ""
            }</div>${mcp?.description ? `<p class="sd">${esc(mcp.description)}</p>` : ""}${mcp?.url ? `<code>${esc(mcp.url)}</code>` : ""}${
              mcp?.tools.length ? `<ul>${mcp.tools.map((t) => `<li><code>${esc(t.name)}</code>${t.description ? ` <span>${esc(t.description)}</span>` : ""}</li>`).join("")}</ul>` : ""
            }</div>`;
          })
          .join("")
      : `<span class="none">None</span>`;
    return `<article class="tile">
      <div class="top"><header><span class="icon" aria-hidden="true">${glyph || esc(title.trim().charAt(0).toUpperCase())}</span><h4>${esc(title)}</h4></header>
      ${media && media.type === "image" ? `<div class="thumb"><img src="${esc(media.url)}" alt="${esc(media.alt ?? "")}" loading="lazy"></div>` : ""}</div>
      ${widget?.description ? `<p class="desc">${esc(widget.description)}</p>` : ""}
      ${
        widget
          ? `<div class="cap"><h5>Widget skills</h5>${skills}</div><div class="cap"><h5>Widget MCPs</h5>${servers}</div>`
          : `<span class="builtin">Built-in widget</span>`
      }
    </article>`;
  }

  private node(n: LayoutNode | null | undefined, data: PluginPageData): string {
    if (!n) return "";
    if ("leaf" in n) return this.tile(n.leaf, data);
    const { direction, fractions, children } = n.split;
    const horizontal = direction === "horizontal";
    const template = children.map((_, i) => `minmax(0, ${fractions[i] ?? 1}fr)`).join(" ");
    return `<div class="split ${horizontal ? "horizontal" : "vertical"}" style="${horizontal ? "grid-template-columns" : "grid-template-rows"}: ${template}">${children
      .map((c) => this.node(c, data))
      .join("")}</div>`;
  }

  /** The popover's rows: every widget the session type declares, marked when a tab of the layout places it. */
  private widgetRows(s: SessionPart, data: PluginPageData): string {
    const placed = placedWidgets([s]);
    return s.widgets
      .map((id) => {
        const widget = widgetOf(`widget:${id}`, data) ?? data.widgets.find((w) => w.id === id) ?? null;
        const title = widget?.title ?? builtIn[id]?.[0] ?? id;
        const desc = widget?.description ?? "Built-in widget";
        const inLayout = placed.has(id) || placed.has(`widget:${id}`);
        return `<div class="wp-row"><span><b>${esc(title)}</b><small>${esc(desc.slice(0, 70))}</small></span>${inLayout ? `<span class="wp-in">in layout</span>` : ""}</div>`;
      })
      .join("");
  }

  protected paint(): void {
    const v = this.data;
    if (!v) return;
    const tabs: LayoutTab[] = v.session.layout;
    if (!tabs.length) {
      render(this, ":host{display:none}", "");
      return;
    }
    if (this.tab >= tabs.length) this.tab = 0;
    const current = tabs[this.tab];
    const sid = esc(v.session.id);
    const items = current.tree ? layoutItems(current.tree) : current.openItems;
    const actions = items
      .flatMap((i) => widgetOf(i, v.data)?.actions ?? [])
      .map((a) => `<span class="ta${a.style === "primary" ? " primary" : ""}" title="Widget action">${esc(a.title)}</span>`)
      .join("");
    const root = render(
      this,
      `:host { display: block; }
       ${headingCss}
       .window { position: relative; border: 1px solid var(--w42-separator); border-radius: var(--w42-radius-panel); }
       .tabs { position: relative; display: flex; align-items: center; gap: 8px; padding: 8px; background: var(--w42-elevated); border-radius: var(--w42-radius-panel) var(--w42-radius-panel) 0 0; }
       .tabs [role="tab"] { all: unset; cursor: pointer; padding: 7px 20px; border-radius: 6px; font-size: var(--w42-font-size-small); color: var(--w42-text-secondary); }
       .tabs [role="tab"][aria-selected="true"] { background: var(--w42-surface); color: var(--w42-text-primary); box-shadow: 0 1px 4px var(--w42-separator); }
       .tabs [role="tab"]:focus-visible, .add:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       .actions { margin-left: auto; display: flex; gap: 6px; align-items: center; padding-left: var(--w42-space-3); }
       .ta, .add { all: unset; box-sizing: border-box; padding: 7px 12px; border: 1px solid var(--w42-separator); border-radius: var(--w42-pill-radius); background: var(--w42-surface);
                   color: var(--w42-text-primary); font-size: var(--w42-font-size-small); font-weight: 500; line-height: 1; white-space: nowrap; }
       .ta.primary { background: var(--w42-success); border-color: var(--w42-success); color: var(--w42-on-accent); }
       .add { cursor: pointer; background: transparent; color: var(--w42-text-secondary); }
       .pop { position: absolute; right: 8px; top: calc(100% + 6px); z-index: 30; width: 300px; padding: 8px; border: 1px solid var(--w42-separator); border-radius: var(--w42-radius-panel);
              background: var(--w42-surface); box-shadow: var(--w42-glass-shadow); }
       .pop[hidden] { display: none; }
       .wp-h { padding: 6px 8px; font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); letter-spacing: 0.08em; color: var(--w42-text-tertiary); }
       .wp-row { display: flex; justify-content: space-between; align-items: center; gap: var(--w42-space-2); padding: 8px; border-radius: 8px; }
       .wp-row:hover { background: var(--w42-chip-fill); }
       .wp-row b { display: block; font-size: var(--w42-font-size-small); font-weight: 600; }
       .wp-row small { display: block; font-size: var(--w42-font-size-meta); color: var(--w42-text-secondary); }
       .wp-in { font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); color: var(--w42-accent-fg); white-space: nowrap; }
       .scroll { overflow-x: auto; background: var(--w42-elevated); border-radius: 0 0 var(--w42-radius-panel) var(--w42-radius-panel); }
       .scroll:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: -2px; }
       .stage { height: 460px; min-width: 640px; box-sizing: border-box; padding: 16px; }
       .split { display: grid; gap: 12px; width: 100%; height: 100%; min-width: 0; min-height: 0; }
       .split.vertical { grid-template-columns: minmax(0, 1fr); }
       .tile { min-width: 0; min-height: 0; height: 100%; box-sizing: border-box; display: flex; flex-direction: column; overflow-y: auto; scrollbar-width: thin;
               padding: 22px 22px 26px; border: 1px solid var(--w42-separator); border-radius: 8px; background: var(--w42-surface); }
       .tile header { display: flex; flex-direction: column; align-items: flex-start; gap: 10px; }
       .icon { display: grid; place-items: center; width: 40px; height: 40px; border-radius: 10px; background: var(--w42-elevated); border: 1px solid var(--w42-separator); color: var(--w42-accent-fg); font-size: 18px; }
       .tile h4 { margin: 0; font-size: 19px; font-weight: 600; letter-spacing: -0.02em; line-height: 1.2; }
       .desc { margin: 8px 0 14px; padding-bottom: 14px; border-bottom: 1px solid var(--w42-separator); font-size: 13.5px; line-height: 1.6; color: var(--w42-text-secondary); }
       .top { display: flex; justify-content: space-between; align-items: flex-start; gap: var(--w42-space-4); }
       .thumb { width: 132px; flex: none; aspect-ratio: 16 / 9; border-radius: 6px; overflow: hidden; border: 1px solid var(--w42-separator); background: var(--w42-elevated); }
       .thumb img { display: block; width: 100%; height: 100%; object-fit: cover; object-position: top; }
       .cap { margin: 0 0 14px; }
       .sk { margin-bottom: 10px; padding: 14px 16px; border: 1px solid var(--w42-separator); border-radius: 10px; background: var(--w42-backdrop); }
       .sk .skill { font-weight: 600; color: var(--w42-accent-fg); }
       .sk .skill::before { content: ""; }
       .sd { margin: 8px 0 0; padding-top: 8px; border-top: 1px solid var(--w42-separator); font-size: var(--w42-font-size-small); line-height: 1.6; color: var(--w42-text-secondary); }
       .sb { margin-top: 8px; padding-top: 8px; border-top: 1px solid var(--w42-separator); font-size: var(--w42-font-size-small); line-height: 1.6; color: var(--w42-text-primary); }
       .sb h1, .sb h2, .sb h3 { margin: 0 0 4px; font-size: var(--w42-font-size-body); font-weight: 600; }
       .sb p, .sb .li { margin: 4px 0; } .sb pre { white-space: pre-wrap; font-family: var(--w42-font-mono); }
       .mhead { display: flex; justify-content: space-between; align-items: center; gap: var(--w42-space-2); font-size: var(--w42-font-size-small); }
       .badge { padding: 2px 8px; border-radius: 10px; background: var(--w42-chip-fill); font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); color: var(--w42-text-secondary); white-space: nowrap; }
       .sk ul { margin: 8px 0 0; padding-left: 18px; font-size: var(--w42-font-size-meta); } .sk code { font-family: var(--w42-font-mono); font-size: var(--w42-font-size-meta); overflow-wrap: anywhere; }
       .cap h5 { margin: 0 0 8px; padding-top: 12px; border-top: 1px solid var(--w42-separator); font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); font-weight: 600; letter-spacing: 0.08em; text-transform: uppercase; color: var(--w42-text-tertiary); }
       .skills { display: flex; flex-direction: column; align-items: flex-start; gap: 4px; }
       .skill, .mcp { all: unset; display: block; padding: 3px 0; font-family: var(--w42-font-mono); font-size: 13px; line-height: 1.4; color: var(--w42-text-primary); overflow-wrap: anywhere; }
       .skill { cursor: pointer; }
       .skill::before { content: "◆ "; color: var(--w42-accent); }
       .skill:hover { color: var(--w42-accent-fg); }
       .skill:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       .mcp::before { content: "⌁ "; color: var(--w42-text-secondary); }
       .none, .builtin { font-size: var(--w42-font-size-meta); color: var(--w42-text-tertiary); }
       .builtin { font-family: var(--w42-font-mono); }
       @media (max-width: 760px) { .stage { height: 320px; min-width: 600px; padding: 12px; } .tabs [role="tab"] { padding: 7px 16px; font-size: var(--w42-font-size-meta); } .tile { padding: 16px; } }`,
      `<div class="window">
         <div class="tabs" role="tablist" aria-label="${esc(v.session.name)} layouts">${tabs
           .map(
             (t, i) =>
               `<button type="button" role="tab" id="${sid}-tab-${i}" aria-selected="${i === this.tab}" aria-controls="${sid}-panel" tabindex="${i === this.tab ? 0 : -1}" data-i="${i}">${esc(t.name)}</button>`,
           )
           .join("")}
           <div class="actions">${actions}<button type="button" class="add" aria-haspopup="true" aria-expanded="${this.menuOpen}">＋ Widget</button></div>
           <div class="pop" role="dialog" aria-label="Widgets in this session" ${this.menuOpen ? "" : "hidden"}><div class="wp-h">WIDGETS IN THIS SESSION</div>${this.widgetRows(v.session, v.data)}</div>
         </div>
         <div class="scroll" tabindex="0" aria-label="${esc(v.session.name)} layout schematic"><div class="stage" role="tabpanel" id="${sid}-panel" aria-labelledby="${sid}-tab-${this.tab}">${
           current.tree ? this.node(current.tree, v.data) : `<div class="split horizontal" style="grid-template-columns: ${current.openItems.map(() => "minmax(0, 1fr)").join(" ")}">${current.openItems.map((i) => this.tile(i, v.data)).join("")}</div>`
         }</div></div>
       </div>`,
    );

    const tablist = root.querySelector('[role="tablist"]')!;
    tablist.querySelectorAll<HTMLElement>('[role="tab"]').forEach((b) => {
      b.addEventListener("click", () => this.select(Number(b.dataset.i), tabs.length));
      b.addEventListener("keydown", (e) => {
        const key = (e as KeyboardEvent).key;
        if (key !== "ArrowRight" && key !== "ArrowLeft") return;
        e.preventDefault();
        this.select((this.tab + (key === "ArrowRight" ? 1 : tabs.length - 1)) % tabs.length, tabs.length, true);
      });
    });
    const add = root.querySelector<HTMLElement>(".add")!;
    add.addEventListener("click", (e) => {
      e.stopPropagation();
      this.menuOpen = !this.menuOpen;
      this.paint();
    });
    root.querySelector(".pop")!.addEventListener("click", (e) => e.stopPropagation());
    root.querySelectorAll<HTMLElement>("[data-skill]").forEach((b) => b.addEventListener("click", () => this.emit("w42-skill", { name: b.dataset.skill })));
    root.querySelector(".window")!.addEventListener("keydown", (e) => {
      if ((e as KeyboardEvent).key === "Escape" && this.menuOpen) {
        this.menuOpen = false;
        this.paint();
        this.shadowRoot!.querySelector<HTMLElement>(".add")?.focus();
      }
    });
    // Outside click closes the popover; the listener lives on the document only while it is open.
    if (this.outside) document.removeEventListener("click", this.outside);
    this.outside = undefined;
    if (this.menuOpen) {
      this.outside = () => {
        this.menuOpen = false;
        this.paint();
      };
      document.addEventListener("click", this.outside);
    }
  }

  private select(index: number, total: number, focus = false): void {
    this.tab = Math.max(0, Math.min(total - 1, index));
    this.menuOpen = false;
    this.paint();
    if (focus) this.shadowRoot!.querySelector<HTMLElement>(`[role="tab"][data-i="${this.tab}"]`)?.focus();
  }
}

define("w42-session-layout", W42SessionLayout);
