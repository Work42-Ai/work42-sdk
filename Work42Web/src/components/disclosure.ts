import { define, render } from "../define";

/**
 * `<w42-disclosure open>`: a full-width row (put its title in `slot="summary"`) that opens a body.
 * The chevron turns 90° in 150 ms, the body animates its height, and keyboard focus draws the accent ring.
 * Fires `toggle` with `detail.open`.
 */
export class W42Disclosure extends HTMLElement {
  static observedAttributes = ["open"];

  connectedCallback(): void {
    const root = render(
      this,
      `:host { display: block; }
       .head { all: unset; box-sizing: border-box; display: flex; align-items: center; justify-content: space-between;
               gap: var(--w42-space-3); width: 100%; cursor: pointer; font: inherit; color: var(--w42-text-primary);
               padding: var(--w42-space-3) 0; }
       .head:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; border-radius: var(--w42-radius-button); }
       .chev { flex: none; width: 1em; height: 1em; color: var(--w42-text-tertiary);
               transition: transform var(--w42-motion-fast); }
       :host([open]) .chev { transform: rotate(90deg); }
       .body { display: grid; grid-template-rows: 0fr; transition: grid-template-rows var(--w42-motion); }
       :host([open]) .body { grid-template-rows: 1fr; }
       .inner { overflow: hidden; min-height: 0; }
       :host(:not([open])) .inner { visibility: hidden; }
       @media (prefers-reduced-motion: reduce) { .chev, .body { transition: none; } }`,
      `<button class="head" part="head" type="button" aria-expanded="false" aria-controls="body">
         <slot name="summary"></slot>
         <svg class="chev" viewBox="0 0 16 16" aria-hidden="true"><path d="M6 3.5 10.5 8 6 12.5" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></svg>
       </button>
       <div class="body" id="body" part="body" role="region"><div class="inner"><slot></slot></div></div>`,
    );
    root.querySelector(".head")?.addEventListener("click", () => this.toggle());
    this.sync();
  }

  attributeChangedCallback(): void {
    this.sync();
  }

  get open(): boolean {
    return this.hasAttribute("open");
  }

  set open(value: boolean) {
    this.toggleAttribute("open", value);
  }

  toggle(): void {
    this.open = !this.open;
    this.dispatchEvent(new CustomEvent("toggle", { detail: { open: this.open }, bubbles: true }));
  }

  private sync(): void {
    this.shadowRoot?.querySelector(".head")?.setAttribute("aria-expanded", String(this.open));
    // Closed content is out of the tab order and the accessibility tree.
    this.shadowRoot?.querySelector(".body")?.toggleAttribute("inert", !this.open);
  }
}

define("w42-disclosure", W42Disclosure);
