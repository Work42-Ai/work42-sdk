import { define, glassCss, glassFallbackCss, render } from "../define";

/**
 * `<w42-pill-button variant="primary|secondary|glass" href="…" disabled>`: the capsule button.
 * Primary is the accent, secondary the raised chip, glass the Liquid Glass capsule.
 * With `href` it renders a link, otherwise a button; either way the native control keeps keyboard behaviour.
 */
export class W42PillButton extends HTMLElement {
  static observedAttributes = ["variant", "href", "disabled"];

  connectedCallback(): void {
    this.update();
  }

  attributeChangedCallback(): void {
    if (this.isConnected) this.update();
  }

  private update(): void {
    const href = this.getAttribute("href");
    const disabled = this.hasAttribute("disabled");
    const tag = href && !disabled ? "a" : "button";
    const attrs = tag === "a" ? `href="${href}"` : `type="button"${disabled ? " disabled" : ""}`;
    const variant = this.getAttribute("variant") ?? "secondary";
    render(
      this,
      `:host { display: inline-flex; }
       .c { all: unset; box-sizing: border-box; display: inline-flex; align-items: center; justify-content: center; gap: var(--w42-space-2);
            height: var(--w42-pill-height); padding: 0 var(--w42-pill-pad-x); border-radius: var(--w42-pill-radius);
            font: inherit; font-size: var(--w42-font-size-body); font-weight: 600; white-space: nowrap; cursor: pointer;
            transition: filter var(--w42-motion-fast); }
       .c:hover { filter: brightness(0.97); }
       @media (prefers-reduced-motion: reduce) { .c { transition: none; } }
       .c:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       .c[disabled] { opacity: 0.45; cursor: default; }
       .primary { background: var(--w42-accent); color: var(--w42-on-accent); }
       .secondary { background: var(--w42-chip-fill); color: var(--w42-accent-fg); }
       .neutral { background: color-mix(in srgb, var(--w42-text-primary) 8%, var(--w42-elevated)); color: var(--w42-text-primary); font-weight: 500; }
       .glass { ${glassCss} color: var(--w42-text-primary); font-weight: 500; }
       ${glassFallbackCss}`,
      `<${tag} class="c ${variant} ${variant === "glass" ? "glass" : ""}" part="control" ${attrs}><slot></slot></${tag}>`,
    );
  }
}

define("w42-pill-button", W42PillButton);
