import { define, render } from "../define";
import { providerLogo } from "../provider-logos";
import type { Stage, Workflow } from "../plugin-page-data";
import { esc, gateWords, prettyGate, stageColor, symbol } from "../util";
import { DataElement, headingCss } from "./base";

export interface StageView {
  stage: Stage;
  workflow: Workflow;
}

/** `<w42-stage-inspector>`: what happens when a session enters a stage. */
export class W42StageInspector extends DataElement<StageView> {
  protected paint(): void {
    const v = this.data;
    if (!v) return;
    const { stage, workflow } = v;
    const out = workflow.transitions.filter((t) => t.from === stage.name);
    const rules = workflow.stageRules.filter((r) => r.stage === stage.name);
    const logo = providerLogo(stage.provider);
    render(
      this,
      `:host { display: block; }
       ${headingCss}
       .head { display: flex; align-items: center; gap: var(--w42-space-2); flex-wrap: wrap; }
       .logo { width: 16px; height: 16px; display: inline-flex; color: var(--w42-text-secondary); }
       .logo svg { width: 100%; height: 100%; }
       section { margin-top: var(--w42-space-4); }
       ul { margin: var(--w42-space-1) 0 0; padding-left: var(--w42-space-5); }
       pre { margin: 0; white-space: pre-wrap; font-family: var(--w42-font-mono); font-size: var(--w42-font-size-small); color: var(--w42-text-secondary);
             max-height: 300px; overflow: auto; }`,
      `<w42-card>
         <div class="head"><h3>${esc(stage.name)}</h3>
           ${stage.isInitial ? `<w42-chip tone="accent">Start</w42-chip>` : ""}${stage.isTerminal ? `<w42-chip tone="success">Finish</w42-chip>` : ""}
           ${stage.model ? `<span class="meta head">${logo ? `<span class="logo">${logo}</span>` : ""}${esc(stage.model)}</span>` : ""}</div>
         <section><div class="label">Enters when</div><p>${esc(gateWords(stage.entryGate))}</p>
           ${stage.entryGate ? `<w42-disclosure><span slot="summary" class="meta">Gate as stored</span><pre>${esc(prettyGate(stage.entryGate))}</pre></w42-disclosure>` : ""}</section>
         ${out.length ? `<section><div class="label">Can move to</div><ul>${out.map((t) => `<li><strong>${esc(t.to)}</strong>${t.description ? ` <span class="muted">${esc(t.description)}</span>` : ""}</li>`).join("")}</ul></section>` : ""}
         ${rules.length ? `<section><div class="label">Rules in this stage</div><ul>${rules.map((r) => `<li><w42-chip tone="${r.action === "allow" ? "success" : "danger"}">${esc(r.action)}</w42-chip> <span class="muted">${esc(r.kind)}</span> <span class="mono">${esc(r.pattern)}</span></li>`).join("")}</ul></section>` : ""}
         ${stage.entryPrompt ? `<section><w42-disclosure><span slot="summary">What the agent is told</span><pre>${esc(stage.entryPrompt)}</pre></w42-disclosure></section>` : ""}
       </w42-card>`,
    );
  }
}

/** `<w42-workflow-graph>`: the stages in order; selecting one shows its inspector. Fires `w42-stage` with `{ name }`. */
export class W42WorkflowGraph extends DataElement<Workflow> {
  private selected = 0;

  protected paint(): void {
    const w = this.data;
    if (!w) return;
    const stages = [...w.stages].sort((a, b) => a.ordinal - b.ordinal);
    if (this.selected >= stages.length) this.selected = 0;
    const current = stages[this.selected];
    const root = render(
      this,
      `:host { display: block; }
       ${headingCss}
       .track { display: flex; align-items: stretch; gap: var(--w42-space-1); overflow-x: auto; padding-bottom: var(--w42-space-2); }
       .arrow { align-self: center; color: var(--w42-text-tertiary); flex: none; }
       button { all: unset; box-sizing: border-box; cursor: pointer; flex: 1 1 0; min-width: 120px; display: flex; flex-direction: column; gap: var(--w42-space-1);
                padding: var(--w42-space-3); border-radius: var(--w42-card-radius); background: var(--w42-card-bg);
                border: 1px solid var(--w42-card-border); transition: border-color var(--w42-motion-fast); }
       button[aria-pressed="true"] { border-color: var(--_c, var(--w42-accent)); box-shadow: inset 0 0 0 1px var(--_c, var(--w42-accent)); }
       button:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       .n { display: inline-grid; place-items: center; width: 22px; height: 22px; border-radius: var(--w42-radius-pill);
            background: var(--_c, var(--w42-accent)); color: var(--w42-on-accent); font-size: var(--w42-font-size-meta); font-weight: 650; }
       .name { color: var(--w42-text-primary); font-weight: 600; }
       .inspector { margin-top: var(--w42-space-3); }`,
      `<div class="track" role="group" aria-label="${esc(w.name)} stages">${stages
        .map(
          (s, i) =>
            `${i ? `<span class="arrow">${symbol("chevron.right")}</span>` : ""}<button type="button" data-i="${i}" aria-pressed="${i === this.selected}" style="${stageColor(s) ? `--_c:${esc(stageColor(s))}` : ""}">
               <span class="n">${i + 1}</span><span class="name">${esc(s.name)}</span></button>`,
        )
        .join("")}</div>
       <div class="inspector"><w42-stage-inspector></w42-stage-inspector></div>`,
    );
    const inspector = root.querySelector("w42-stage-inspector") as W42StageInspector | null;
    if (inspector && current) inspector.data = { stage: current, workflow: w };
    root.querySelectorAll<HTMLButtonElement>("button[data-i]").forEach((b) =>
      b.addEventListener("click", () => {
        this.selected = Number(b.dataset.i);
        this.paint();
        this.emit("w42-stage", { name: stages[this.selected].name });
      }),
    );
  }
}

define("w42-stage-inspector", W42StageInspector);
define("w42-workflow-graph", W42WorkflowGraph);
