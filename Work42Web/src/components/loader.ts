import { define, glassCss, render } from "../define";

/**
 * `<w42-loader label="Loading plugins">`: the Work42 42 mark, animated, on a Liquid Glass capsule, centered in its box.
 *
 * It is the web twin of the app's `LoadingIndicator` (`Loader42` on `glassCapsuleSurface`), drawn from the same outlines
 * (`Mark42Geometry`): the 4, the 2's top piece and the 2's bottom bar light up one after the other. It fades in after a short
 * delay, so a fast load never flashes it, and it keeps still (all three pieces lit) when the person asked for reduced motion.
 * Give it `role="status"` through the page that mounts it; the label is also its accessible name.
 */
export class W42Loader extends HTMLElement {
  static observedAttributes = ["label"];

  connectedCallback(): void {
    this.update();
  }

  attributeChangedCallback(): void {
    if (this.isConnected) this.update();
  }

  private update(): void {
    const label = this.getAttribute("label") ?? "";
    render(
      this,
      `:host { display: grid; place-items: center; min-height: inherit; }
       .glass { ${glassCss} display: inline-flex; align-items: center; gap: var(--w42-space-3); padding: var(--w42-space-3) var(--w42-space-5);
                border-radius: var(--w42-radius-pill); color: var(--w42-accent); opacity: 0; transform: translateY(6px) scale(0.98);
                animation: enter 320ms cubic-bezier(0.2, 0.7, 0.2, 1) 160ms forwards; }
       svg { display: block; width: 44px; height: 23px; overflow: visible; }
       .p { fill: currentColor; opacity: 0.22; animation: glow 1.4s ease-in-out infinite; }
       .p2 { animation-delay: 0.18s; }
       .p3 { animation-delay: 0.36s; }
       .label { font-size: var(--w42-font-size-meta); font-weight: 600; color: var(--w42-text-secondary); white-space: nowrap; }
       @keyframes enter { to { opacity: 1; transform: none; } }
       @keyframes glow { 0%, 100% { opacity: 0.22; } 35%, 60% { opacity: 1; } }
       @media (prefers-reduced-motion: reduce) {
         .glass { animation: none; opacity: 1; transform: none; }
         .p { animation: none; opacity: 1; }
       }`,
      `<div class="glass" part="glass"><svg viewBox="7 64 242 124" aria-hidden="true" focusable="false">
         <path class="p p1" d="M50 140 L96 140 L96 128 L80 128 L103 103 L135 103 L135 128 L126 128 L126 188 L96 188 L96 166 L8 166 L7 141 L16 134 L80 64 L135 64 L135 90 L100 90 Z"/>
         <path class="p p2" d="M134 64 L222 64 C238 64 249 71 249 87 L249 107 C249 121 240 128 228 128 L134 128 L134 103 L213 103 Q218 103 218 98.5 L218 94.5 Q218 90 213 90 L134 90 Z"/>
         <rect class="p p3" x="135" y="139" width="114" height="27"/>
       </svg>${label ? `<span class="label">${label.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`)}</span>` : ""}</div>`,
    );
  }
}

define("w42-loader", W42Loader);
