import { define, render } from "../define";
import { ICONS } from "../icons.generated";

/** The inner SVG of the open-source (Lucide, ISC) icon for a symbol name, if the set has one. `.fill` and `.circle` variants fall back to their base. */
export function iconMarkup(name: string | undefined): string | undefined {
  if (!name) return undefined;
  return ICONS[name] ?? ICONS[name.replace(/\.(fill|circle|square)$/, "")];
}

/**
 * `<w42-symbol name="puzzlepiece.extension">`: an icon tinted by `currentColor`.
 *
 * Every name the plugin SDK uses has a drawing in the open-source Lucide set (`icons.generated.ts`), so the same icons show
 * on the website, in the app's embedded pages and in the artifact server, with no host support needed. A name outside the
 * set falls back to the SF Symbol PNG masks a Work42 host may serve at `_w42/sf/<name>.png` (`W42Symbol.base`); a host
 * without them sets `enabled = false` and the component draws nothing, so the plugin tile falls back to the plugin's initial.
 */
export class W42Symbol extends HTMLElement {
  static base = "/_w42/sf/";
  /** False on hosts that cannot serve the SF Symbol PNGs (the public website): only the open-source set draws. */
  static enabled = true;
  static observedAttributes = ["name"];

  connectedCallback(): void {
    this.update();
  }

  attributeChangedCallback(): void {
    if (this.isConnected) this.update();
  }

  private update(): void {
    const name = this.getAttribute("name") ?? "";
    const inner = iconMarkup(name);
    if (inner) {
      render(
        this,
        `:host { display: inline-block; width: 1em; height: 1em; vertical-align: middle; color: inherit; }
         svg { display: block; width: 100%; height: 100%; fill: none; stroke: currentColor; stroke-width: 2; stroke-linecap: round; stroke-linejoin: round; }`,
        `<svg viewBox="0 0 24 24" part="symbol" aria-hidden="true" focusable="false">${inner}</svg>`,
      );
      return;
    }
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
    const span = root.querySelector<HTMLElement>(".s");
    if (span && name) span.style.setProperty("--_sym", `url("${W42Symbol.base}${encodeURIComponent(name)}.png")`);
  }
}

define("w42-symbol", W42Symbol);
