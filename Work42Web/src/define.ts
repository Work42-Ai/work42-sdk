// Shared helpers for the custom elements.

/** Registers `ctor` as `<tag>` once; importing the library twice must not throw. */
export function define(tag: string, ctor: CustomElementConstructor): void {
  if (!customElements.get(tag)) customElements.define(tag, ctor);
}

/**
 * The Liquid Glass treatment inside a shadow root (the same declarations as `.w42-glass` in tokens.css,
 * which cannot reach into a shadow tree). Falls back to the solid surface token where blur is unavailable.
 */
export const glassCss = `
  background: var(--w42-glass-fill);
  -webkit-backdrop-filter: saturate(1.6) blur(20px);
  backdrop-filter: saturate(1.6) blur(20px);
  box-shadow: var(--w42-glass-shadow);
  border: 0.5px solid var(--w42-glass-stroke);
`;

export const glassFallbackCss = `
  @supports not ((backdrop-filter: blur(1px)) or (-webkit-backdrop-filter: blur(1px))) {
    .glass { background: var(--w42-surface); }
  }
`;

/** Gives `host` a shadow root holding one style element and the markup, replacing what was there. */
export function render(host: HTMLElement, css: string, html: string): ShadowRoot {
  const root = host.shadowRoot ?? host.attachShadow({ mode: "open" });
  root.innerHTML = `<style>${css}</style>${html}`;
  return root;
}

/** Reads a boolean attribute the way HTML does: present means true. */
export function flag(host: HTMLElement, name: string): boolean {
  return host.hasAttribute(name);
}
