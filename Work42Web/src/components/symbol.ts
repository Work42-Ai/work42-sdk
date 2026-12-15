import { define, render } from "../define";

/**
 * `<w42-symbol name="puzzlepiece.extension">`: an SF Symbol drawn by the host and tinted by `currentColor`.
 *
 * The glyphs are PNG masks the host serves (the Work42 app and the artifact server serve them at
 * `_w42/sf/<name>.png`; the website serves the same files). Set `W42Symbol.base` once if they live elsewhere.
 */
export class W42Symbol extends HTMLElement {
  static base = "/_w42/sf/";
  /**
   * Hosts that may not ship SF Symbols (the public website) set this to false: symbols render nothing and the components
   * that need an icon (the plugin tile) fall back to the plugin's initial.
   */
  static enabled = true;
  static observedAttributes = ["name"];

  connectedCallback(): void {
    this.update();
  }

  attributeChangedCallback(): void {
    if (this.isConnected) this.update();
  }

  private update(): void {
    if (!W42Symbol.enabled) {
      render(this, ":host { display: none; }", "");
      return;
    }
    const root = render(
      this,
      `:host { display: inline-block; width: 1em; height: 1em; vertical-align: middle; color: inherit; }
       .s { display: block; width: 100%; height: 100%; background: currentColor;
            -webkit-mask: var(--_sym) center / contain no-repeat; mask: var(--_sym) center / contain no-repeat; }`,
      `<span class="s" part="symbol" aria-hidden="true"></span>`,
    );
    const name = this.getAttribute("name");
    const span = root.querySelector<HTMLElement>(".s");
    if (span && name) span.style.setProperty("--_sym", `url("${W42Symbol.base}${encodeURIComponent(name)}.png")`);
  }
}

define("w42-symbol", W42Symbol);
