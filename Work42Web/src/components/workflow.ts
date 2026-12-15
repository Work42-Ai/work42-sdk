import { define, render } from "../define";
import { providerLogo } from "../provider-logos";
import type { Stage, Workflow } from "../plugin-page-data";
import { esc, gateHtml, prettyGate, stageColor, symbol } from "../util";
import { DataElement, headingCss } from "./base";

export interface StageView {
  stage: Stage;
  workflow: Workflow;
}

const ruleRows: [string, string][] = [
  ["edit", "Edit files"],
  ["execute", "Commands"],
  ["mcp", "MCP tools"],
];

/** `<w42-stage-inspector>`: what happens when a session enters a stage. Fires `w42-select` with `{ name }` when an outgoing transition is chosen. */
export class W42StageInspector extends DataElement<StageView> {
  protected paint(): void {
    const v = this.data;
    if (!v) return;
    const { stage, workflow } = v;
    const stages = [...workflow.stages].sort((a, b) => a.ordinal - b.ordinal);
    const position = stages.findIndex((s) => s.name === stage.name) + 1;
    const out = workflow.transitions.filter((t) => t.from === stage.name);
    const rules = workflow.stageRules.filter((r) => r.stage === stage.name);
    const logo = providerLogo(stage.provider);
    const providerName = stage.provider === "claude" ? "Claude" : stage.provider === "codex" || stage.provider === "openai" ? "Codex" : (stage.provider ?? "Inherit provider");
    const root = render(
      this,
      `:host { display: block; }
       ${headingCss}
       .panel { border-top: 1px solid var(--w42-separator); }
       .cols { display: grid; grid-template-columns: 1.05fr 1fr; }
       .col { padding: 26px 32px; min-width: 0; }
       .col + .col { border-left: 1px solid var(--w42-separator); background: var(--w42-backdrop); }
       .title { display: flex; align-items: center; justify-content: space-between; gap: var(--w42-space-3); margin-bottom: var(--w42-space-5); }
       .title h3 { font-size: 22px; font-weight: 400; letter-spacing: -0.02em; }
       .title .mono { font-size: var(--w42-listing-meta-size); color: var(--w42-text-tertiary); }
       .label { margin: var(--w42-space-4) 0 var(--w42-space-2); text-transform: uppercase; font-size: var(--w42-listing-meta-size); letter-spacing: 0.04em; }
       w42-disclosure { --_summary: var(--w42-accent-fg); }
       .gate-more .meta { color: var(--w42-accent-fg); font-size: var(--w42-font-size-meta); }
       .col > .label:first-child, .title + .label { margin-top: 0; }
       .prompt { margin: 0; padding: var(--w42-space-4); border-radius: 7px; background: var(--w42-elevated); color: var(--w42-text-secondary); font-size: 13px; line-height: 1.65; white-space: pre-wrap; }
       .chips { display: flex; flex-wrap: wrap; gap: var(--w42-space-2); }
       .chip { display: inline-flex; align-items: center; gap: 6px; padding: 5px 8px; border: 1px solid var(--w42-separator); border-radius: 5px;
               font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); color: var(--w42-text-secondary); }
       .chip svg { width: 14px; height: 14px; display: block; }
       .gate { font-size: 13px; line-height: 1.8; color: var(--w42-text-secondary); }
       .gate ul { margin: 0; padding-left: 18px; }
       .gate li::marker { color: var(--w42-accent); }
       .gate-more { margin-top: var(--w42-space-3); border-top: 1px solid var(--w42-separator); }
       pre { margin: 0; padding: var(--w42-space-4); border-radius: 8px; background: var(--w42-elevated); color: var(--w42-text-secondary); white-space: pre-wrap; overflow-wrap: anywhere;
             font-family: var(--w42-font-mono); font-size: var(--w42-font-size-meta); line-height: 1.6; max-height: 280px; overflow: auto; }
       .out { all: unset; box-sizing: border-box; display: block; width: 100%; padding: 10px 0; border-bottom: 1px solid var(--w42-separator); font-size: 13px; cursor: pointer; color: var(--w42-text-primary); }
       .out span { display: block; margin-top: 3px; font-size: var(--w42-font-size-meta); line-height: 1.5; color: var(--w42-text-tertiary); }
       .out:hover strong { color: var(--w42-accent-fg); }
       .out:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       .bottom { display: grid; grid-template-columns: 1fr 1fr; border-top: 1px solid var(--w42-separator); }
       .tools { padding: 8px 32px; background: var(--w42-backdrop); }
       .toolbox .label { margin: 0; }
       .setup-slot { padding: 0 32px; display: block; min-width: 0; }
       .setup-slot ::slotted(*) { display: block; }
       .row { display: grid; grid-template-columns: 112px minmax(0, 1fr); gap: var(--w42-space-4); padding: 9px 0; border-bottom: 1px solid var(--w42-separator); font-size: 13.5px; align-items: start; }
       .row:last-child { border-bottom: 0; }
       .row .name { font-weight: 500; }
       .pills { display: flex; flex-wrap: wrap; gap: 6px; }
       .tp { padding: 2px 8px; border-radius: 6px; border: 1px solid var(--w42-separator); font-family: var(--w42-font-mono); font-size: 11.5px; }
       .tp.allow { background: color-mix(in srgb, var(--w42-success) 8%, transparent); color: var(--w42-success); border-color: color-mix(in srgb, var(--w42-success) 20%, transparent); }
       .tp.block { background: color-mix(in srgb, var(--w42-danger) 8%, transparent); color: var(--w42-danger); border-color: color-mix(in srgb, var(--w42-danger) 20%, transparent); text-decoration: line-through; }
       .none { font-size: var(--w42-font-size-small); color: var(--w42-text-tertiary); }
       @media (max-width: 1000px) { .bottom { grid-template-columns: 1fr; } .setup-slot { padding: 0 20px; } .cols { grid-template-columns: 1fr; } .col + .col { border-left: 0; border-top: 1px solid var(--w42-separator); } .col, .tools { padding: 20px; } .row { grid-template-columns: 1fr; gap: 8px; } }`,
      `<div class="panel">
         <div class="cols">
           <div class="col">
             <div class="title"><h3>${esc(stage.name)}</h3><span class="mono">STAGE ${position} / ${stages.length}</span></div>
             <div class="label">Entry prompt</div>
             <p class="prompt">${esc(stage.entryPrompt)}</p>
             <div class="label">Provider / model</div>
             <div class="chips"><span class="chip">${logo ? logo : ""}${esc(providerName)}</span><span class="chip">${esc(stage.model || "Inherit model")}</span></div>
           </div>
           <div class="col">
             <div class="label">Entry conditions</div>
             <div class="gate">${gateHtml(stage.entryGate)}</div>
             ${stage.entryGate ? `<div class="gate-more"><w42-disclosure><span slot="summary" class="meta">Raw entry conditions</span><pre>${esc(prettyGate(stage.entryGate))}</pre></w42-disclosure></div>` : ""}
             <div class="label">Outgoing transitions</div>
             ${
               out.length
                 ? out
                     .map((t) => {
                       const target = stages.find((s) => s.name === t.to);
                       return `<button type="button" class="out" data-to="${esc(t.to)}"><strong>${esc(t.to)} ↗</strong>${target?.isTerminal ? `<span>Final stage</span>` : ""}${t.description ? `<span>${esc(t.description)}</span>` : ""}</button>`;
                     })
                     .join("")
                 : `<p class="none">${stage.isTerminal ? "This is the final stage: the session ends here." : "No outgoing transitions are declared."}</p>`
             }
           </div>
         </div>
         <div class="bottom"><div class="tools"><w42-disclosure class="toolbox"><span slot="summary" class="label">Tools in this stage · ${rules.length ? `${rules.length} ${rules.length === 1 ? "rule" : "rules"}` : "no stage-specific rules"}</span>${ruleRows
           .map(([kind, label]) => {
             const rows = rules.filter((r) => r.kind === kind);
             return `<div class="row"><span class="name">${label}</span><div class="pills">${
               rows.length
                 ? rows.map((r) => `<span class="tp ${esc(r.action)}">${r.action === "allow" ? "Allow: " : "Block: "}${esc(r.pattern)}</span>`).join("")
                 : `<span class="none">No stage-specific rules</span>`
             }</div></div>`;
           })
           .join("")}</w42-disclosure></div><div class="setup-slot"><slot name="setup"></slot></div></div>
       </div>`,
    );
    root.querySelectorAll<HTMLElement>("button.out").forEach((b) => b.addEventListener("click", () => this.emit("w42-select", { name: b.dataset.to })));
  }
}

/** The graph is drawn on a 1120 x 350 canvas and scaled to fit; narrower than this it scrolls instead of shrinking further. */
const CANVAS_W = 1120;
const CANVAS_H = 350;
const NODE_W = 166;
const MIN_FIT = 740;

/**
 * `<w42-workflow-graph>`: the stages as cards joined by directed edges, with the selected stage's inspector below.
 * Fires `w42-stage` with `{ name }` when a stage is selected.
 */
export class W42WorkflowGraph extends DataElement<Workflow> {
  private selected = -1;
  private observer?: ResizeObserver;

  disconnectedCallback(): void {
    this.observer?.disconnect();
  }

  /** A long workflow opens past its first stage; a short one opens on it. */
  private initial(count: number): number {
    return count >= 5 ? 1 : 0;
  }

  private edgePath(a: number, b: number, back: number, xs: number[]): string {
    const x1 = xs[a];
    const x2 = xs[b];
    if (b === a + 1) return `M${x1 + NODE_W} 161 L${x2} 161`;
    if (b > a) {
      const lane = 255;
      return `M${x1 + 110} 208 V${lane} Q${x1 + 110} ${lane + 12} ${x1 + 122} ${lane + 12} H${x2 + 60} Q${x2 + 72} ${lane + 12} ${x2 + 72} ${lane} V208`;
    }
    const lane = 91 - back * 7;
    return `M${x1 + 70} 115 V${lane + 10} Q${x1 + 70} ${lane} ${x1 + 60} ${lane} H${x2 + 70} Q${x2 + 60} ${lane} ${x2 + 60} ${lane + 10} V115`;
  }

  protected paint(): void {
    const w = this.data;
    if (!w) return;
    const stages = [...w.stages].sort((a, b) => a.ordinal - b.ordinal);
    if (this.selected < 0 || this.selected >= stages.length) this.selected = this.initial(stages.length);
    const current = stages[this.selected];
    const xs = stages.map((_, i) => (stages.length > 1 ? 35 + (i * (CANVAS_W - 90 - NODE_W)) / (stages.length - 1) : 477));
    let back = 0;
    const edges = w.transitions
      .map((t, i) => {
        const a = stages.findIndex((s) => s.name === t.from);
        const b = stages.findIndex((s) => s.name === t.to);
        if (a < 0 || b < 0 || a === b) return "";
        const d = this.edgePath(a, b, b < a ? back++ : 0, xs);
        const label = `${t.from} → ${t.to}${t.description ? `: ${t.description}` : ""}`;
        return `<path class="edge${b < a ? " back" : ""}${a === this.selected ? " hot" : ""}" d="${d}" marker-end="url(#arrow)" data-e="${i}"></path>
                <path class="edge-hit" d="${d}" tabindex="0" role="button" data-e="${i}" aria-label="${esc(label)}"></path>`;
      })
      .join("");
    const root = render(
      this,
      `:host { display: block; }
       ${headingCss}
       .card { overflow: hidden; border: 1px solid var(--w42-separator); border-radius: 11px; background: var(--w42-card-bg); }
       .toolbar { display: flex; align-items: center; justify-content: space-between; gap: var(--w42-space-3); padding: 16px; border-bottom: 1px solid var(--w42-separator); font-size: 13px; }
       .toolbar .mono { font-size: var(--w42-listing-meta-size); color: var(--w42-text-tertiary); }
       .fit { all: unset; cursor: pointer; padding: 5px 12px; border: 1px solid var(--w42-separator); border-radius: var(--w42-pill-radius); font-size: var(--w42-font-size-meta); white-space: nowrap; color: var(--w42-text-primary); }
       .fit:hover { background: var(--w42-chip-fill); }
       .fit:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       .canvas { position: relative; overflow: hidden; background-color: var(--w42-elevated); background-image: radial-gradient(circle at 12px 12px, var(--w42-separator) 0.7px, transparent 0.8px); background-size: 22px 22px; }
       .graph { position: relative; width: ${CANVAS_W}px; height: ${CANVAS_H}px; transform-origin: top left; }
       .edges { position: absolute; left: 0; top: 0; width: ${CANVAS_W}px; height: ${CANVAS_H}px; overflow: visible; }
       .edge { fill: none; stroke: var(--w42-text-tertiary); stroke-width: 1.4; transition: stroke var(--w42-motion-fast); }
       .edge.back { stroke: color-mix(in srgb, var(--w42-accent) 40%, var(--w42-text-tertiary)); }
       .edge.hot { stroke: var(--w42-accent-fg); stroke-width: 2.3; }
       .edge.hovered { stroke: var(--w42-accent); stroke-width: 3; }
       .edge-hit { fill: none; stroke: transparent; stroke-width: 13; pointer-events: stroke; cursor: help; }
       .edge-hit:focus { stroke: var(--w42-accent); stroke-opacity: 0.2; outline: none; }
       #arrow path { fill: none; stroke: var(--w42-text-tertiary); stroke-width: 1.2; }
       .node { all: unset; box-sizing: border-box; position: absolute; top: 115px; width: ${NODE_W}px; height: 93px; padding: 12px 14px; cursor: pointer; border-radius: 11px;
               border: 1px solid var(--w42-separator); background: var(--w42-surface); box-shadow: 0 5px 12px var(--w42-chip-fill); transition: transform var(--w42-motion-fast); --_c: var(--w42-accent); }
       .node:hover { transform: translateY(-2px); }
       .node:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       .node[aria-pressed="true"] { border-color: var(--_c); box-shadow: 0 0 0 3px color-mix(in srgb, var(--_c) 12%, transparent); }
       .node strong { font-size: 13px; font-weight: 500; color: var(--w42-text-primary); vertical-align: middle; }
       .sicon { display: inline-flex; align-items: center; justify-content: center; width: 25px; height: 25px; margin-right: 7px; border-radius: 7px; vertical-align: middle;
                background: color-mix(in srgb, var(--_c) 10%, var(--w42-surface)); color: var(--_c); font-size: var(--w42-font-size-small); font-weight: 600; }
       .node small { display: block; margin-top: 8px; font-family: var(--w42-font-mono); font-size: 9px; color: var(--w42-text-tertiary); }
       .port { position: absolute; right: -4px; top: 42px; width: 7px; height: 7px; border-radius: 50%; border: 1px solid var(--w42-text-tertiary); background: var(--w42-surface); }
       .graphlabel { position: absolute; left: 32px; bottom: 18px; font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); color: var(--w42-text-tertiary); }
       .tip { position: absolute; z-index: 5; max-width: 360px; padding: 8px 12px; border-radius: 8px; font-size: var(--w42-font-size-small); line-height: 1.5; pointer-events: none;
              background: var(--w42-surface); color: var(--w42-text-primary); box-shadow: var(--w42-glass-shadow); }
       .tip[hidden] { display: none; }
       @media (prefers-reduced-motion: reduce) { .node, .edge { transition: none; } .node:hover { transform: none; } }`,
      `<div class="card">
         <div class="toolbar"><div><span>${esc(w.slug)}</span> <span class="mono"> / WORKFLOW PREVIEW</span></div><button type="button" class="fit">Fit / reset view</button></div>
         <div class="canvas"><div class="graph">
           <svg class="edges" viewBox="0 0 ${CANVAS_W} ${CANVAS_H}" aria-hidden="false"><defs><marker id="arrow" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M0 0 8 4 0 8"></path></marker></defs>${edges}</svg>
           ${stages
             .map((s, i) => {
               const colour = stageColor(s);
               return `<button type="button" class="node" data-i="${i}" aria-pressed="${i === this.selected}" style="left:${xs[i]}px${colour ? `;--_c:${esc(colour)}` : ""}">
                 <span class="sicon" aria-hidden="true">${symbol(s.icon) || i + 1}</span><strong>${esc(s.name)}</strong>
                 <small>${s.isInitial ? "START" : s.isTerminal ? "TERMINAL" : `STAGE ${i + 1}`} · ${s.entryGate ? "ENTRY GATE" : "NO ENTRY GATE"}</small><i class="port"></i></button>`;
             })
             .join("")}
           <div class="graphlabel">${stages.length} STAGES / ${w.transitions.length} DIRECTED TRANSITIONS · SELECT A STAGE · HOVER EDGES FOR CONDITIONS</div>
           <div class="tip" role="tooltip" hidden></div>
         </div></div>
         <w42-stage-inspector><slot name="setup" slot="setup"></slot></w42-stage-inspector>
       </div>`,
    );
    const inspector = root.querySelector("w42-stage-inspector") as W42StageInspector | null;
    if (inspector && current) inspector.data = { stage: current, workflow: w };
    inspector?.addEventListener("w42-select", (e) => {
      const i = stages.findIndex((s) => s.name === (e as CustomEvent<{ name: string }>).detail.name);
      if (i >= 0) this.choose(i, stages);
    });
    root.querySelectorAll<HTMLButtonElement>("button[data-i]").forEach((b) => b.addEventListener("click", () => this.choose(Number(b.dataset.i), stages)));

    // Edges: hover, focus or click names the transition; Escape puts the label away.
    const tip = root.querySelector<HTMLElement>(".tip")!;
    const graph = root.querySelector<HTMLElement>(".graph")!;
    const canvas = root.querySelector<HTMLElement>(".canvas")!;
    root.querySelectorAll<SVGPathElement>(".edge-hit").forEach((hit) => {
      const edge = root.querySelector<SVGPathElement>(`.edge[data-e="${hit.dataset.e}"]`);
      const t = w.transitions[Number(hit.dataset.e)];
      const show = (event: Event) => {
        tip.textContent = `${t.from} → ${t.to}${t.description ? ` · ${t.description}` : ""}`;
        tip.hidden = false;
        const box = graph.getBoundingClientRect();
        const scale = box.width / CANVAS_W || 1;
        const at = event instanceof MouseEvent && event.clientX ? { x: event.clientX, y: event.clientY } : (() => {
          const r = hit.getBoundingClientRect();
          return { x: r.left + r.width / 2, y: r.bottom };
        })();
        tip.style.left = `${Math.max(8, Math.min(CANVAS_W - 368, (at.x - box.left) / scale + 12))}px`;
        tip.style.top = `${Math.max(8, (at.y - box.top) / scale + 15)}px`;
        edge?.classList.add("hovered");
      };
      const hide = () => {
        tip.hidden = true;
        edge?.classList.remove("hovered");
      };
      hit.addEventListener("pointermove", show);
      hit.addEventListener("focus", show);
      hit.addEventListener("click", show);
      hit.addEventListener("pointerleave", hide);
      hit.addEventListener("blur", hide);
      hit.addEventListener("keydown", (e) => {
        if ((e as KeyboardEvent).key === "Escape") hide();
      });
    });

    // Scale the 1120 px canvas to the width we have (never below 740 px, where it scrolls), and again when the width changes.
    const fit = () => {
      const width = canvas.clientWidth || this.clientWidth;
      if (!width) return;
      const scale = Math.min(1, Math.max(MIN_FIT, width) / CANVAS_W);
      graph.style.transform = `scale(${scale})`;
      graph.style.width = `${CANVAS_W * scale}px`;
      canvas.style.height = `${CANVAS_H * scale}px`;
      canvas.style.overflowX = width < MIN_FIT ? "auto" : "hidden";
      graph.dataset.fitScale = String(scale);
    };
    fit();
    this.observer?.disconnect();
    if (typeof ResizeObserver !== "undefined") {
      this.observer = new ResizeObserver(fit);
      this.observer.observe(canvas);
    }
    root.querySelector(".fit")?.addEventListener("click", () => {
      fit();
      canvas.scrollLeft = 0;
    });
  }

  private choose(i: number, stages: Stage[]): void {
    this.selected = i;
    this.paint();
    this.emit("w42-stage", { name: stages[i].name });
  }
}

define("w42-stage-inspector", W42StageInspector);
define("w42-workflow-graph", W42WorkflowGraph);
