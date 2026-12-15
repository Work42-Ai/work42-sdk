// @work42/web: importing this module registers every element.
// Pair it with `@work42/web/tokens.css`, or set the same `--w42-*` custom properties from the host.

import { W42Card } from "./components/card";
import { W42Chip } from "./components/chip";
import { W42Disclosure } from "./components/disclosure";
import { W42PillButton } from "./components/pill-button";
import { W42Segmented } from "./components/segmented";
import { W42Symbol } from "./components/symbol";

export { W42Card, W42Chip, W42Disclosure, W42PillButton, W42Segmented, W42Symbol };
export { define, glassCss } from "./define";

/** Every tag this package defines, for hosts and tests that need the list. */
export const tags = [
  "w42-symbol",
  "w42-disclosure",
  "w42-segmented",
  "w42-chip",
  "w42-pill-button",
  "w42-card",
] as const;

declare global {
  interface HTMLElementTagNameMap {
    "w42-symbol": W42Symbol;
    "w42-disclosure": W42Disclosure;
    "w42-segmented": W42Segmented;
    "w42-chip": W42Chip;
    "w42-pill-button": W42PillButton;
    "w42-card": W42Card;
  }
}
