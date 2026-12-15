import { define, render } from "../define";

/** `<w42-chip tone="accent|success|warning|danger">Local</w42-chip>`: a small status label. */
export class W42Chip extends HTMLElement {
  static observedAttributes = ["tone"];

  connectedCallback(): void {
    this.update();
  }

  attributeChangedCallback(): void {
    if (this.isConnected) this.update();
  }

  private update(): void {
    render(
      this,
      `:host { display: inline-flex; }
       .chip { display: inline-flex; align-items: center; gap: var(--w42-space-1); height: 20px; padding: 0 var(--w42-space-2);
               border-radius: var(--w42-radius-pill); font-size: var(--w42-font-size-meta); font-weight: 600; white-space: nowrap;
               background: var(--w42-chip-fill); color: var(--w42-text-secondary); box-shadow: inset 0 0 0 0.5px var(--w42-chip-stroke); }
       :host([tone="accent"]) .chip { background: var(--w42-capsule-tint); color: var(--w42-capsule-fg); box-shadow: none; }
       :host([tone="success"]) .chip { background: color-mix(in srgb, var(--w42-success) 14%, transparent); color: var(--w42-success); box-shadow: none; }
       :host([tone="warning"]) .chip { background: color-mix(in srgb, var(--w42-warning) 14%, transparent); color: var(--w42-warning); box-shadow: none; }
       :host([tone="danger"]) .chip { background: color-mix(in srgb, var(--w42-danger) 14%, transparent); color: var(--w42-danger); box-shadow: none; }`,
      `<span class="chip" part="chip"><slot></slot></span>`,
    );
  }
}

define("w42-chip", W42Chip);
