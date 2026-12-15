import { define, render } from "../define";

/** `<w42-card interactive>`: the raised surface every plugin card and panel sits on. */
export class W42Card extends HTMLElement {
  connectedCallback(): void {
    render(
      this,
      `:host { display: block; }
       .card { box-sizing: border-box; height: 100%; background: var(--w42-card-bg); border: 1px solid var(--w42-card-border);
               border-radius: var(--w42-card-radius); padding: var(--w42-card-pad-y) var(--w42-card-pad-x);
               color: var(--w42-text-primary); transition: transform var(--w42-motion), box-shadow var(--w42-motion); }
       :host([interactive]) .card { cursor: pointer; }
       :host([interactive]) .card:hover { transform: translateY(-2px); box-shadow: var(--w42-glass-shadow); }
       @media (prefers-reduced-motion: reduce) { .card { transition: none; } :host([interactive]) .card:hover { transform: none; } }`,
      `<div class="card" part="card"><slot></slot></div>`,
    );
  }
}

define("w42-card", W42Card);
