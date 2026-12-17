// @work42/web: importing this module registers every element.
// Pair it with `@work42/web/tokens.css`, or set the same `--w42-*` custom properties from the host.

import { W42Card } from "./components/card";
import { W42Chip } from "./components/chip";
import { W42Disclosure } from "./components/disclosure";
import { W42Loader } from "./components/loader";
import { W42PillButton } from "./components/pill-button";
import { W42Segmented } from "./components/segmented";
import { W42Symbol } from "./components/symbol";

import {
  W42FactsStrip,
  W42InfoGrid,
  W42McpCard,
  W42MediaRail,
  W42PluginCard,
  W42PluginHeader,
  W42Search,
  W42SkillCard,
} from "./components/plugin-parts";
import { W42StageInspector, W42WorkflowGraph } from "./components/workflow";
import { W42SessionLayout, W42SessionNav, W42SessionSection } from "./components/session";
import { W42PluginPage, pageViews } from "./components/plugin-page";
import { W42PluginSearch } from "./components/plugin-search";

export { W42Card, W42Chip, W42Disclosure, W42Loader, W42PillButton, W42Segmented, W42Symbol };
export {
  W42FactsStrip,
  W42InfoGrid,
  W42McpCard,
  W42MediaRail,
  W42PluginCard,
  W42PluginHeader,
  W42Search,
  W42SkillCard,
  W42StageInspector,
  W42WorkflowGraph,
  W42SessionLayout,
  W42SessionNav,
  W42SessionSection,
  W42PluginPage,
  W42PluginSearch,
  pageViews,
};
export { define, glassCss } from "./define";
export type * from "./plugin-page-data";
export { cardSummary, importablePieces } from "./plugin-page-data";
export { gateHtml, gateWords } from "./util";
export { searchPlugins, searchTerms } from "./search";

/** Every tag this package defines, for hosts and tests that need the list. */
export const tags = [
  "w42-symbol",
  "w42-loader",
  "w42-disclosure",
  "w42-segmented",
  "w42-chip",
  "w42-pill-button",
  "w42-card",
  "w42-plugin-header",
  "w42-facts-strip",
  "w42-media-rail",
  "w42-info-grid",
  "w42-skill-card",
  "w42-mcp-card",
  "w42-plugin-card",
  "w42-search",
  "w42-stage-inspector",
  "w42-workflow-graph",
  "w42-session-layout",
  "w42-session-section",
  "w42-session-nav",
  "w42-plugin-page",
  "w42-plugin-search",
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
