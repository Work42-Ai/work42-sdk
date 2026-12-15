import { define, render } from "../define";
import type { LayoutNode, LayoutTab, PluginPageData, SessionPart } from "../plugin-page-data";
import { count, esc, sentenceList, symbol } from "../util";
import { DataElement, headingCss } from "./base";

export interface SessionView {
  session: SessionPart;
  data: PluginPageData;
}

const builtIn: Record<string, [string, string]> = {
  chat: ["Chat", "bubble.left.and.bubble.right"],
  files: ["Files", "folder"],
  terminal: ["Terminal", "terminal"],
  editor: ["Editor", "doc.text"],
  browser: ["Browser", "globe"],
  artifacts: ["Artifacts", "square.stack.3d.up"],
};

/** `<w42-session-layout>`: the panes of a session type as proportional boxes, one tab at a time. */
export class W42SessionLayout extends DataElement<SessionView> {
  private tab = 0;

  private leaf(item: string, data: PluginPageData): string {
    let label: string;
    let icon: string;
    if (item.startsWith("widget:")) {
      const id = item.slice("widget:".length);
      const widget = data.widgets.find((w) => w.id === id);
      label = widget?.title ?? id;
      icon = widget?.icon ?? "rectangle.on.rectangle";
    } else {
      [label, icon] = builtIn[item] ?? [item, "square"];
    }
    return `<div class="leaf">${symbol(icon)}<span>${esc(label)}</span></div>`;
  }

  private node(n: LayoutNode | null | undefined, data: PluginPageData): string {
    if (!n) return "";
    if ("leaf" in n) return this.leaf(n.leaf, data);
    const { direction, fractions, children } = n.split;
    const total = fractions.reduce((a, b) => a + b, 0) || 1;
    return `<div class="split ${direction}">${children
      .map((c, i) => `<div class="cell" style="flex:${(fractions[i] ?? 1) / total}">${this.node(c, data)}</div>`)
      .join("")}</div>`;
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
    const root = render(
      this,
      `:host { display: block; }
       ${headingCss}
       .frame { margin-top: var(--w42-space-3); height: 220px; padding: var(--w42-space-2); border-radius: var(--w42-card-radius);
                background: var(--w42-elevated); border: 1px solid var(--w42-card-border); }
       .split { display: flex; gap: var(--w42-space-2); height: 100%; }
       .split.vertical { flex-direction: column; }
       .cell { min-width: 0; min-height: 0; }
       .leaf { height: 100%; box-sizing: border-box; display: flex; align-items: center; justify-content: center; gap: var(--w42-space-2);
               border-radius: var(--w42-radius-button); background: var(--w42-surface); border: 1px solid var(--w42-separator);
               color: var(--w42-text-secondary); font-size: var(--w42-font-size-small); }
       .frame > .leaf { height: 100%; }`,
      `${
        tabs.length > 1
          ? `<w42-segmented value="${esc(tabs[this.tab].id)}">${tabs.map((t) => `<button data-value="${esc(t.id)}">${esc(t.name)}</button>`).join("")}</w42-segmented>`
          : ""
      }<div class="frame" role="img" aria-label="Layout of ${esc(tabs[this.tab].name)}">${this.node(tabs[this.tab].tree, v.data)}</div>`,
    );
    root.querySelector("w42-segmented")?.addEventListener("change", (e) => {
      const id = (e as CustomEvent<{ value: string }>).detail.value;
      this.tab = Math.max(0, tabs.findIndex((t) => t.id === id));
      this.paint();
    });
  }
}

/** `<w42-session-section>`: everything about one session type. */
export class W42SessionSection extends DataElement<SessionView> {
  static observedAttributes = ["only"];

  attributeChangedCallback(): void {
    if (this.isConnected && this.data) this.paint();
  }

  protected paint(): void {
    const v = this.data;
    if (!v) return;
    const s = v.session;
    // `only="workflow"` or `only="layout"`: the widget's tabs show one part of the session type.
    const only = this.getAttribute("only");
    const widgets = s.widgets.map((id) => v.data.widgets.find((w) => w.id === id)?.title ?? id);
    const root = render(
      this,
      `:host { display: block; }
       ${headingCss}
       .head { display: flex; align-items: center; gap: var(--w42-space-3); }
       .head w42-symbol { color: var(--w42-accent-fg); font-size: 1.4em; }
       section { margin-top: var(--w42-space-5); }
       .args { display: flex; flex-wrap: wrap; gap: var(--w42-space-2); margin-top: var(--w42-space-2); }
       ul { margin: var(--w42-space-1) 0 0; padding-left: var(--w42-space-5); }`,
      `<div class="head">${symbol(s.icon ?? "rectangle.stack")}<div><h2 style="margin:0">${esc(s.name)}</h2>${s.description ? `<p class="muted">${esc(s.description)}</p>` : ""}</div></div>
       ${
         s.args.length
           ? `<section><div class="label">You provide</div><div class="args">${s.args
               .map((a) => `<w42-chip${a.required ? ' tone="accent"' : ""}>${esc(a.label)}${a.required ? " · required" : ""}</w42-chip>`)
               .join("")}</div></section>`
           : ""
       }
       ${s.intent ? `<section><div class="label">Start it from anywhere</div><p>${esc(s.intent.title)} <span class="meta mono">${esc(s.intent.id)}</span></p></section>` : ""}
       ${s.workflow && only !== "layout" ? `<section><div class="label">How it works: ${esc(count(s.workflow.stages.length, "step"))}</div><w42-workflow-graph></w42-workflow-graph></section>` : ""}
       ${s.layout.length && only !== "workflow" ? `<section><div class="label">What you see</div><w42-session-layout></w42-session-layout></section>` : ""}
       ${
         s.sessionSkills.length || s.sessionMcps.length || widgets.length
           ? `<section><div class="label">Brings along</div><ul>
               ${widgets.length ? `<li>Widgets: ${esc(sentenceList(widgets))}</li>` : ""}
               ${s.sessionSkills.length ? `<li>Skills: ${esc(sentenceList(s.sessionSkills))}</li>` : ""}
               ${s.sessionMcps.length ? `<li>MCP servers: ${esc(sentenceList(s.sessionMcps))}</li>` : ""}</ul></section>`
           : ""
       }`,
    );
    const graph = root.querySelector("w42-workflow-graph") as (HTMLElement & { data?: unknown }) | null;
    if (graph && s.workflow) graph.data = s.workflow;
    const layout = root.querySelector("w42-session-layout") as (HTMLElement & { data?: unknown }) | null;
    if (layout) layout.data = v;
  }
}

/** `<w42-session-nav>`: a pill row that jumps between session types on pages with several. */
export class W42SessionNav extends DataElement<SessionPart[]> {
  protected paint(): void {
    const items = this.data ?? [];
    if (items.length < 2) {
      render(this, ":host{display:none}", "");
      return;
    }
    const root = render(
      this,
      `:host { display: block; }
       .nav { display: flex; gap: var(--w42-space-2); flex-wrap: wrap; }`,
      `<nav class="nav" aria-label="Session types">${items.map((s) => `<w42-pill-button variant="secondary" data-id="${esc(s.id)}">${esc(s.name)}</w42-pill-button>`).join("")}</nav>`,
    );
    root.querySelectorAll<HTMLElement>("w42-pill-button").forEach((b) =>
      b.addEventListener("click", () => this.emit("w42-jump", { id: b.dataset.id })),
    );
  }
}

define("w42-session-layout", W42SessionLayout);
define("w42-session-section", W42SessionSection);
define("w42-session-nav", W42SessionNav);
