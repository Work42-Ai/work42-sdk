// PluginPageData: the one JSON shape every plugin page renders.
//
// It is produced in two places with the same extractor (PluginPageExtractor in Work42Core):
//   - at publish time, written into `plugins/{id}/versions/{v}.page` in the catalog;
//   - in the app, for an installed copy, handed to the page through `window.work42PluginData`.
// The components never compute layout from a manifest; they only render this.

export interface MediaItem {
  type: "image" | "video";
  url: string;
  alt?: string;
  caption?: string;
}

export interface PluginInfo {
  id: string;
  name: string;
  version: string;
  tagline: string;
  description: string;
  readme?: string;
  /** SF Symbol name for the icon tile when there is no icon image. */
  icon?: string;
  /** Tile colour for the icon (any CSS colour string; the publisher chose it, so it is data, not a token). */
  color?: string;
  iconURL?: string;
  media: MediaItem[];
  repository?: string;
  keywords: string[];
  requires: string[];
  sdkVersion?: string;
  runtime?: string;
  /** Human-readable package size, e.g. "14 MB". */
  size?: string;
  /** SPDX id of the licence (`MIT`), shown in Information. */
  license?: string;
}

/**
 * A plugin this one copied pieces from (`work42 plugin import`). Credit, not a dependency: the page links to the original
 * and installs nothing for it.
 */
export interface BuiltFrom {
  /** The source plugin's id. */
  source: string;
  /** The version the copy was taken from. */
  version: string;
  /** What was copied, e.g. "Session type · pr-review" (the source's own ids). */
  pieces: string[];
  /** Whether the author has changed the copies since. */
  edited: boolean;
}

export interface Publisher {
  displayName: string;
  avatarURL?: string;
  teamId?: string;
}

export interface ArgDecl {
  key: string;
  label: string;
  type: string;
  required: boolean;
  placeholder?: string;
  options?: string[];
}

export interface IntentDecl {
  id: string;
  title: string;
  params: string[];
}

export interface Stage {
  name: string;
  ordinal: number;
  isInitial: boolean;
  isTerminal: boolean;
  entryPrompt: string;
  /** The entry gate as the JSON string the workflow engine stores. */
  entryGate?: string;
  icon?: string;
  colorLight?: string;
  colorDark?: string;
  model?: string;
  provider?: string;
}

export interface Transition {
  from: string;
  to: string;
  description: string;
}

export interface StageRule {
  stage: string;
  kind: "execute" | "edit" | "mcp" | string;
  pattern: string;
  action: "allow" | "block" | string;
}

export interface Workflow {
  slug: string;
  name: string;
  description?: string;
  stages: Stage[];
  transitions: Transition[];
  stageRules: StageRule[];
}

/** A layout split tree: leaves name an item (`chat`, `widget:<id>`, `files`, `terminal`, …). */
export type LayoutNode =
  | { leaf: string }
  | { split: { direction: "horizontal" | "vertical"; fractions: number[]; children: LayoutNode[] } };

export interface LayoutTab {
  id: string;
  name: string;
  openItems: string[];
  /** Absent (or null) for a tab with no split tree. */
  tree?: LayoutNode | null;
}

export interface SessionPart {
  id: string;
  name: string;
  icon?: string;
  description?: string;
  args: ArgDecl[];
  intent?: IntentDecl;
  layout: LayoutTab[];
  /** Skill names loaded for the whole session. */
  sessionSkills: string[];
  /** MCP ids (into `PluginPageData.mcps`) available to the whole session. */
  sessionMcps: string[];
  /** Widget ids (into `PluginPageData.widgets`) the session's layouts use. */
  widgets: string[];
  workflow: Workflow | null;
  /** The session type's position in the plugin (its `sort_order`); sessions are shown in this order. */
  sortOrder?: number;
}

export interface WidgetAction {
  title: string;
  style?: string;
}

export interface WidgetPart {
  id: string;
  title: string;
  description?: string;
  icon?: string;
  /** The widget's own image as a `data:image/png;base64,…` URI; wins over `icon` wherever the widget is shown. */
  iconImage?: string;
  skills: string[];
  mcps: string[];
  media: MediaItem[];
  actions: WidgetAction[];
}

/**
 * A plugin another plugin needs (`plugin.requires`), resolved by the host: the page shows one card per needed plugin, so a person
 * sees what Get brings along. `status` is what the app knows of it (the website knows nothing and leaves it out); `missing` marks
 * an id the catalog does not have.
 */
export interface NeedCard {
  id: string;
  name: string;
  version?: string;
  publisher?: string;
  tagline?: string;
  icon?: string;
  iconURL?: string;
  color?: string;
  /** Titles of the widgets it adds, and names of the session types. */
  widgetTitles: string[];
  sessionNames: string[];
  status?: "installed" | "update" | "builtin";
  missing?: boolean;
}

export interface SkillPart {
  name: string;
  description: string;
  body: string;
  /** The file inside the plugin folder, and its text as written (frontmatter included). */
  path?: string;
  source?: string;
}

export interface McpTool {
  name: string;
  description?: string;
}

export interface McpPart {
  id: string;
  title: string;
  description: string;
  kind: "extension" | "url";
  url?: string;
  tools: McpTool[];
}

export interface PermissionDecl {
  name: string;
  reason: string;
  target?: string;
  access?: string;
}

export interface FileAccess {
  path: string;
  mode: string;
  reason?: string;
}

export interface VersionRow {
  version: string;
  sdk?: string;
  date?: string;
  size?: string;
  notes?: string;
  /** `public` or `private`: only versions published to the catalog have one. */
  visibility?: "public" | "private";
}

export interface PluginPageData {
  plugin: PluginInfo;
  publisher: Publisher | null;
  sessions: SessionPart[];
  widgets: WidgetPart[];
  skills: SkillPart[];
  mcps: McpPart[];
  permissions: PermissionDecl[];
  fileAccess: FileAccess[];
  appGroups: string[];
  versions: VersionRow[];
  /** The plugins this one copied pieces from; absent when it imported nothing. */
  builtFrom?: BuiltFrom[];
}

/** One piece of a plugin another plugin can copy with `work42 plugin import <plugin>/<spec>`. */
export interface ImportPiece {
  /** What the command takes after the plugin id: `session-type:<id>`, `widget:<id>`, `skill:<name>`, `workflow:<slug>`, `intent:<id>`. */
  spec: string;
  kind: "session-type" | "widget" | "workflow" | "intent" | "skill";
  /** What the person sees: the session's or widget's title. */
  label: string;
}

/**
 * The pieces of this plugin that can be imported. A session type stands for itself and what it needs (its workflow, button, skills
 * and widgets come along), so only those are listed with it; widgets and skills are listed when no session type already brings them.
 */
export function importablePieces(data: PluginPageData): ImportPiece[] {
  const pieces: ImportPiece[] = data.sessions.map((s) => ({ spec: `session-type:${s.id}`, kind: "session-type" as const, label: s.name }));
  const covered = new Set(data.sessions.flatMap((s) => s.widgets));
  const coveredSkills = new Set(data.sessions.flatMap((s) => s.sessionSkills));
  for (const w of data.widgets) if (!covered.has(w.id)) pieces.push({ spec: `widget:${w.id}`, kind: "widget", label: w.title });
  for (const k of data.skills) if (!coveredSkills.has(k.name)) pieces.push({ spec: `skill:${k.name}`, kind: "skill", label: k.name });
  return pieces;
}

/** A card on the search home: the part of the page data a plugin card needs. */
export function cardSummary(data: PluginPageData): {
  id: string;
  name: string;
  publisher: string;
  tagline: string;
  icon?: string;
  color?: string;
  sessions: { name: string; stages: number }[];
  sessionCount: number;
  widgetCount: number;
} {
  return {
    id: data.plugin.id,
    name: data.plugin.name,
    publisher: data.publisher?.displayName ?? "",
    tagline: data.plugin.tagline,
    icon: data.plugin.icon,
    color: data.plugin.color,
    sessions: data.sessions.map((s) => ({ name: s.name, stages: s.workflow?.stages.length ?? 0 })),
    sessionCount: data.sessions.length,
    widgetCount: data.widgets.length,
  };
}
