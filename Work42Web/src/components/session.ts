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
    // On the web page each part has a heading and a sentence on what it is; the widget's tabs show the part bare.
    const web = only === null;
    const part = (id: string, title: string, blurb: string, doc: string, docLabel: string) =>
      web
        ? `<div class="part-head" data-for="${id}"><h3>${title}</h3><p class="part-sub">${blurb} <a href="${doc}" target="_blank" rel="noopener">${docLabel} ↗</a></p></div>`
        : "";
    const root = render(
      this,
      `:host { display: block; }
       ${headingCss}
       .head { display: flex; align-items: flex-start; gap: var(--w42-space-4); }
       .head .sym { flex: none; display: grid; place-items: center; width: 44px; height: 44px; border-radius: var(--w42-radius-panel);
                    background: var(--w42-elevated); color: var(--w42-accent-fg); font-size: 22px; }
       .head h2 { margin: 0; font-size: 24px; letter-spacing: -0.025em; font-weight: var(--w42-weight-heading); }
       .head p { margin-top: var(--w42-space-1); font-size: var(--w42-font-size-body); color: var(--w42-text-secondary); }
       section { margin-top: var(--w42-space-5); }
       .part { margin-top: var(--w42-space-10); scroll-margin-top: 160px; }
       .part + .part { border-top: 1px solid var(--w42-separator); padding-top: var(--w42-space-10); }
       .part-head { margin-bottom: var(--w42-space-5); }
       .part-head h3 { font-size: var(--w42-font-size-title); }
       .part-sub { margin-top: var(--w42-space-2); max-width: 72ch; color: var(--w42-text-secondary); font-size: var(--w42-font-size-body); line-height: 1.6; }
       .part-sub a { color: var(--w42-accent-fg); text-decoration: none; white-space: nowrap; }
       .part-sub a:hover { text-decoration: underline; }
       .setup { display: block; }
       .setup dl { display: grid; grid-template-columns: 120px minmax(0, 1fr); gap: 10px 20px; align-items: baseline; margin: 0; padding: 4px 0 var(--w42-space-4); font-size: var(--w42-font-size-body); }
       .setup dt { font-family: var(--w42-font-mono); font-size: var(--w42-font-size-meta); text-transform: uppercase; color: var(--w42-text-tertiary); }
       .setup dd { margin: 0; }
       .args { display: flex; flex-wrap: wrap; gap: 6px; }
       .arg { display: inline-flex; gap: 6px; align-items: baseline; padding: 3px 10px; border: 1px solid var(--w42-separator); border-radius: var(--w42-pill-radius); font-size: 13px; }
       .arg small { font-size: 11.5px; color: var(--w42-text-tertiary); }
       .arg.req small { color: var(--w42-accent-fg); }
       ul { margin: var(--w42-space-1) 0 0; padding-left: var(--w42-space-5); }`,
      `<div class="head"><span class="sym" aria-hidden="true">${symbol(s.icon ?? "rectangle.stack") || esc(s.name.trim().charAt(0).toUpperCase())}</span><div><h2>${esc(s.name)}</h2>${s.description ? `<p>${esc(s.description)}</p>` : ""}</div></div>
       ${s.workflow && only !== "layout" ? `<section class="part" data-part="workflow">${part("workflow", "Workflow", "The steps this session moves through, from start to finish. Each step sets what the agent is told, which model runs it and which tools it may use. A session moves to the next step on its own once that step's conditions are met.", "/docs/sdk/workflows/", "How workflows work")}${web ? "" : `<div class="label">How it works: ${esc(count(s.workflow.stages.length, "step"))}</div>`}<w42-workflow-graph>${
         s.intent || s.args.length
           ? `<w42-disclosure class="setup" slot="setup" open><span slot="summary">Session setup</span><dl>
               ${s.intent ? `<dt>Start action</dt><dd>${esc(s.intent.title)}</dd>` : ""}
               ${s.args.length ? `<dt>Asks for</dt><dd><div class="args">${s.args.map((a) => `<span class="arg${a.required ? " req" : ""}">${esc(a.label)}<small>${a.required ? "required" : "optional"}</small></span>`).join("")}</div></dd>` : ""}
             </dl></w42-disclosure>`
           : ""
       }</w42-workflow-graph></section>` : ""}
       ${s.layout.length && only !== "workflow" ? `<section class="part" data-part="layout">${part("layout", "Layout &amp; widgets", "The tabs a new session opens with and the widgets inside each one. Widgets are panels that sit next to your agent, and each widget can bring its own skills and tools, which the agent only gets while that widget is in the session.", "/docs/sdk/widgets/", "About widgets")}${web ? "" : `<div class="label">What you see</div>`}<w42-session-layout></w42-session-layout></section>` : ""}
       ${
         s.sessionSkills.length || s.sessionMcps.length || widgets.length
           ? `<section class="part" data-part="capabilities">${part("capabilities", "Session skills &amp; MCPs", "Loaded for the whole session, whichever widgets are open. Skills are instructions the agent reads; MCPs give it tools it can call. Widget-specific skills and MCPs are listed on each widget above.", "/docs/sdk/plugins/", "About skills and MCPs")}${web ? "" : `<div class="label">Brings along</div>`}<ul>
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

  /** The part sections that exist, in page order. */
  parts(): string[] {
    return Array.from(this.shadowRoot?.querySelectorAll<HTMLElement>("[data-part]") ?? []).map((p) => p.dataset.part!);
  }

  /** The element of one part (`workflow`, `layout` or `capabilities`), or the whole section when there is no such part. */
  partElement(part: string | null): HTMLElement {
    return (part && this.shadowRoot?.querySelector<HTMLElement>(`[data-part="${part}"]`)) || this;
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
