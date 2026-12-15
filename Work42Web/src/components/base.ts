import { render } from "../define";
import { readData } from "../util";

/**
 * A custom element that paints from a `data` property (or a JSON `data` attribute).
 * Setting `data` repaints; the element never reads anything else.
 */
export abstract class DataElement<T> extends HTMLElement {
  private value?: T;

  get data(): T | undefined {
    return readData<T>(this, this.value);
  }

  set data(next: T | undefined) {
    this.value = next;
    if (this.isConnected) this.refresh();
  }

  connectedCallback(): void {
    this.refresh();
  }

  /** Paints the data, or an empty shell until there is some. */
  private refresh(): void {
    if (this.data === undefined) render(this, ":host { display: block; }", "");
    else this.paint();
  }

  protected abstract paint(): void;

  /** Fires a bubbling, composed event so hosts outside the shadow tree can listen. */
  protected emit(name: string, detail?: unknown): void {
    this.dispatchEvent(new CustomEvent(name, { detail, bubbles: true, composed: true }));
  }
}

/** Shared by every card-like panel: the section heading style. */
export const headingCss = `
  h2 { margin: 0 0 var(--w42-space-3); font-size: var(--w42-font-size-heading); letter-spacing: var(--w42-letter-spacing-display);
       color: var(--w42-text-primary); font-weight: var(--w42-weight-heading); }
  h3 { margin: 0; font-size: var(--w42-font-size-title); color: var(--w42-text-primary); font-weight: var(--w42-weight-title); }
  p { margin: 0; }
  .muted { color: var(--w42-text-secondary); }
  .meta { color: var(--w42-text-tertiary); font-size: var(--w42-font-size-meta); }
  .label { font-family: var(--w42-label-font); text-transform: var(--w42-label-transform); letter-spacing: var(--w42-letter-spacing-label); font-size: var(--w42-font-size-label);
           color: var(--w42-text-tertiary); font-weight: var(--w42-label-weight); }
  .mono { font-family: var(--w42-font-mono); }
`;
