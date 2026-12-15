import { define, render } from "../define";
import type { PluginPageData, SkillPart } from "../plugin-page-data";
import { esc, renderMarkdown } from "../util";

/** The session types and widgets that load a skill, in the order the page lists them. */
export function skillOwners(data: PluginPageData, name: string): { sessions: string[]; widgets: string[] } {
  return {
    sessions: data.sessions.filter((s) => s.sessionSkills.includes(name)).map((s) => s.name),
    widgets: data.widgets.filter((w) => w.skills.includes(name)).map((w) => w.title),
  };
}

/**
 * `<w42-skill-sheet>`: a modal reader for the plugin's skill files. `data` is the page; `open(name)` shows one skill. It offers the previous
 * and next file, the sessions and widgets that load the skill, the file's path, a Rendered / Markdown toggle (Markdown is the file as
 * written) and a list of every file. The native dialog traps focus and Escape closes it.
 */
export class W42SkillSheet extends HTMLElement {
  data?: PluginPageData;
  private index = 0;
  private rawMode = false;
  private skills(): SkillPart[] {
    return this.data?.skills ?? [];
  }

  open(name?: string): void {
    const skills = this.skills();
    if (!skills.length) return;
    const at = name ? skills.findIndex((s) => s.name === name) : 0;
    this.index = at < 0 ? 0 : at;
    this.paint();
    const dialog = this.shadowRoot?.querySelector("dialog");
    if (dialog && !dialog.open) {
      if (typeof dialog.showModal === "function") dialog.showModal();
      else dialog.setAttribute("open", "");
    }
  }

  close(): void {
    const dialog = this.shadowRoot?.querySelector("dialog");
    if (dialog?.open) {
      if (typeof dialog.close === "function") dialog.close();
      else dialog.removeAttribute("open");
    }
  }

  get current(): SkillPart | undefined {
    return this.skills()[this.index];
  }

  private paint(): void {
    const d = this.data;
    const skills = this.skills();
    const skill = skills[this.index];
    if (!d || !skill) return;
    const owners = skillOwners(d, skill.name);
    const loadedBy = [...owners.sessions, ...owners.widgets.map((w) => `${w} (widget)`)];
    const path = skill.path ?? `skills/${skill.name}/SKILL.md`;
    const source = skill.source ?? `---\nname: ${skill.name}\ndescription: ${skill.description}\n---\n\n${skill.body}\n`;
    const wasOpen = this.shadowRoot?.querySelector("dialog")?.open ?? false;
    const root = render(
      this,
      `:host { display: contents; }
       dialog { box-sizing: border-box; width: min(960px, calc(100% - 32px)); height: min(720px, calc(100% - 48px)); padding: 0; border: 1px solid var(--w42-separator);
                border-radius: var(--w42-radius-panel); background: var(--w42-surface); color: var(--w42-text-primary); font-family: var(--w42-font-sans); overflow: hidden; }
       dialog[open] { display: flex; flex-direction: column; }
       dialog::backdrop { background: var(--w42-chip-fill); backdrop-filter: blur(4px); }
       .top, .bar, .foot { display: flex; align-items: center; justify-content: space-between; gap: var(--w42-space-4); padding: 14px 24px; flex: none; }
       .top { border-bottom: 1px solid var(--w42-separator); font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); letter-spacing: 0.06em; color: var(--w42-text-secondary); }
       .bar { border-bottom: 1px solid var(--w42-separator); font-family: var(--w42-font-mono); font-size: var(--w42-font-size-small); }
       .foot { border-top: 1px solid var(--w42-separator); font-size: var(--w42-font-size-small); color: var(--w42-text-secondary); }
       button { all: unset; cursor: pointer; box-sizing: border-box; padding: 6px 13px; border: 1px solid var(--w42-separator); border-radius: var(--w42-pill-radius); font-size: var(--w42-font-size-small); color: var(--w42-text-primary); }
       button:hover:not([disabled]) { background: var(--w42-chip-fill); }
       button[disabled] { opacity: 0.4; cursor: default; }
       button:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       .main { display: flex; flex: 1; min-height: 0; }
       .files { flex: none; width: 260px; overflow-y: auto; padding: var(--w42-space-3); border-right: 1px solid var(--w42-separator); background: var(--w42-backdrop); }
       .files[hidden] { display: none; }
       .files button { display: block; width: 100%; margin-bottom: 4px; border: 0; border-radius: 8px; text-align: left; padding: 8px 10px; }
       .files button[aria-current="true"] { background: var(--w42-surface); box-shadow: 0 1px 4px var(--w42-separator); }
       .files small { display: block; margin-top: 2px; color: var(--w42-text-tertiary); font-size: var(--w42-font-size-meta); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
       .body { flex: 1; min-width: 0; overflow-y: auto; padding: var(--w42-space-6) var(--w42-space-8); font-size: 14px; line-height: 1.7; }
       .body .desc { margin-bottom: var(--w42-space-4); color: var(--w42-text-secondary); font-style: italic; }
       .body h1 { font-size: 28px; } .body h2 { font-size: 22px; } .body h3 { font-size: 18px; }
       .body h1, .body h2, .body h3 { margin: var(--w42-space-5) 0 var(--w42-space-2); letter-spacing: -0.02em; font-weight: 500; }
       .body p { margin: var(--w42-space-2) 0; } .body .li { margin: 5px 0; padding-left: 15px; }
       .body pre, pre { margin: var(--w42-space-3) 0; padding: var(--w42-space-4); border-radius: 8px; background: var(--w42-elevated); white-space: pre-wrap; overflow-wrap: anywhere;
                        font-family: var(--w42-font-mono); font-size: var(--w42-font-size-small); line-height: 1.6; }
       .body code { font-family: var(--w42-font-mono); font-size: 0.9em; }
       .nav { display: flex; gap: var(--w42-space-2); }
       @media (max-width: 760px) { .files { position: absolute; inset: 0; z-index: 2; width: auto; } .top, .bar, .foot { padding: 12px 20px; flex-wrap: wrap; } .body { padding: 20px; } }`,
      `<dialog aria-label="Skill file reader">
         <div class="top"><span>PACKAGE / SKILL FILES</span><button type="button" data-close>Close reader ×</button></div>
         <div class="bar"><span>${esc(path)}</span><span class="nav"><button type="button" data-browse aria-expanded="false">Browse all ${skills.length}</button><button type="button" data-raw>${this.rawMode ? "Rendered" : "Markdown"}</button></span></div>
         <div class="main">
           <aside class="files" hidden aria-label="Skill files">${skills
             .map((s, i) => `<button type="button" data-i="${i}" aria-current="${i === this.index}">${esc(s.name)}<small>${esc(s.description)}</small></button>`)
             .join("")}</aside>
           <article class="body" tabindex="0">${this.rawMode ? `<pre>${esc(source)}</pre>` : `<p class="desc">${esc(skill.description)}</p>${renderMarkdown(skill.body)}`}</article>
         </div>
         <div class="foot"><span>${loadedBy.length ? `Loaded by ${esc(loadedBy.join(" · "))}` : "Not loaded by a session type or widget directly"}</span>
           <span class="nav"><button type="button" data-step="-1" ${this.index === 0 ? "disabled" : ""}>← Previous</button><button type="button" data-step="1" ${this.index === skills.length - 1 ? "disabled" : ""}>Next →</button></span></div>
       </dialog>`,
    );
    const dialog = root.querySelector("dialog")!;
    if (wasOpen) {
      if (typeof dialog.showModal === "function") dialog.showModal();
      else dialog.setAttribute("open", "");
    }
    root.querySelector("[data-close]")!.addEventListener("click", () => this.close());
    root.querySelector("[data-raw]")!.addEventListener("click", () => {
      this.rawMode = !this.rawMode;
      this.paint();
    });
    const files = root.querySelector<HTMLElement>(".files")!;
    const browse = root.querySelector<HTMLElement>("[data-browse]")!;
    browse.addEventListener("click", () => {
      files.hidden = !files.hidden;
      browse.setAttribute("aria-expanded", String(!files.hidden));
    });
    root.querySelectorAll<HTMLElement>("[data-i]").forEach((b) =>
      b.addEventListener("click", () => {
        this.index = Number(b.dataset.i);
        this.paint();
      }),
    );
    root.querySelectorAll<HTMLElement>("[data-step]").forEach((b) =>
      b.addEventListener("click", () => {
        this.index = Math.max(0, Math.min(skills.length - 1, this.index + Number(b.dataset.step)));
        this.paint();
      }),
    );
  }
}

define("w42-skill-sheet", W42SkillSheet);
