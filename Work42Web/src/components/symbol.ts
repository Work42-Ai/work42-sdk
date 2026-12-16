import { define, render } from "../define";
import { LUCIDE_NAMES } from "../icons.generated";

/** Whether the name is a Lucide icon. There is no other icon vocabulary: a plugin that declares anything else cannot be published. */
export function isLucide(name: string | undefined): name is string {
  return !!name && LUCIDE_NAMES.has(name);
}

/**
 * `<w42-symbol name="git-pull-request">`: a Lucide icon (ISC licence) tinted by `currentColor`.
 *
 * Lucide is the one icon vocabulary of the SDK, shared by the Mac app and the marketplace. The SVG files are served by the host
 * at `W42Symbol.base` + `<name>.svg` (the app and the artifact server serve them from Work42UI's resources, the website from
 * `public/_w42/lucide`). Set `W42Symbol.base` once if the files live elsewhere.
 */
export class W42Symbol extends HTMLElement {
  static base = "/_w42/lucide/";
  /** Hosts that serve no icon files set this to false: symbols render nothing and the plugin tile shows the plugin's initial. */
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
    const name = this.getAttribute("name") ?? "";
    const span = root.querySelector<HTMLElement>(".s");
    if (span && name) span.style.setProperty("--_sym", `url("${W42Symbol.base}${encodeURIComponent(name)}.svg")`);
  }
}

define("w42-symbol", W42Symbol);
