import { define, render } from "../define";

/**
 * `<w42-segmented value="workflow">` with `<button data-value="workflow">Workflow</button>` children.
 * A highlight slides under the selected segment in 200 ms. Fires `change` with `detail.value`.
 */
export class W42Segmented extends HTMLElement {
  static observedAttributes = ["value"];

  connectedCallback(): void {
    const root = render(
      this,
      `:host { display: inline-block; }
       .track { position: relative; display: inline-flex; padding: 2px; border-radius: var(--w42-radius-pill);
                background: var(--w42-chip-fill); box-shadow: inset 0 0 0 0.5px var(--w42-chip-stroke); }
       .hl { position: absolute; top: 2px; bottom: 2px; left: 0; border-radius: var(--w42-radius-pill);
             background: var(--w42-surface); box-shadow: var(--w42-glass-shadow);
             width: var(--_w, 0px); transform: translateX(var(--_x, 0px));
             transition: transform var(--w42-motion), width var(--w42-motion); }
       @media (prefers-reduced-motion: reduce) { .thumb, .pill, .slider { transition: none; } * { transition: none !important; } }
       ::slotted(button) { all: unset; box-sizing: border-box; position: relative; z-index: 1; cursor: pointer;
                           padding: 0 var(--w42-space-3); height: calc(var(--w42-pill-height) - 4px);
                           display: inline-flex; align-items: center; font: inherit; font-size: var(--w42-font-size-small);
                           color: var(--w42-text-secondary); white-space: nowrap; }
       ::slotted(button[aria-selected="true"]) { color: var(--w42-text-primary); font-weight: 600; }
       ::slotted(button:focus-visible) { outline: 2px solid var(--w42-focus-ring); border-radius: var(--w42-radius-pill); }`,
      `<div class="track" role="tablist"><div class="hl" part="highlight"></div><slot></slot></div>`,
    );
    // The segments are light-DOM children, so the host sees their clicks in every engine.
    if (!this.wired) {
      this.wired = true;
      this.addEventListener("click", (event) => {
        const button = (event.target as HTMLElement).closest?.("button[data-value]") as HTMLElement | null;
        if (!button || !this.contains(button)) return;
        this.select(button.dataset.value ?? "");
      });
    }
    root.querySelector("slot")?.addEventListener("slotchange", () => this.sync());
    this.sync();
  }

  private wired = false;

  attributeChangedCallback(): void {
    if (this.isConnected) this.sync();
  }

  get value(): string {
    return this.getAttribute("value") ?? this.segments()[0]?.dataset.value ?? "";
  }

  set value(next: string) {
    this.setAttribute("value", next);
  }

  /** Selects `value`, moves the highlight and reports the change. */
  select(value: string): void {
    if (value === this.value) return;
    this.value = value;
    this.dispatchEvent(new CustomEvent("change", { detail: { value }, bubbles: true }));
  }

  private segments(): HTMLElement[] {
    return Array.from(this.querySelectorAll<HTMLElement>("button[data-value]"));
  }

  private sync(): void {
    const current = this.value;
    let active: HTMLElement | undefined;
    for (const segment of this.segments()) {
      const selected = segment.dataset.value === current;
      segment.setAttribute("role", "tab");
      segment.setAttribute("aria-selected", String(selected));
      if (selected) active = segment;
    }
    if (!active) return;
    this.style.setProperty("--_x", `${active.offsetLeft}px`);
    this.style.setProperty("--_w", `${active.offsetWidth}px`);
  }
}

define("w42-segmented", W42Segmented);
