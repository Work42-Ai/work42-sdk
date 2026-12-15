// Regenerates fixtures/*.json, the test and demo data for the plugin page components.
//
//   release-captain.json  the example plugin used in the confirmed marketplace design, converted from
//                         scripts/sources/release-captain.raw.json
//   linear42.json         the real linear42 plugin, read from a work42-plugins checkout
//                         (WORK42_PLUGINS_DIR, default ../../work42-plugins)
//
// The conversion mirrors what PluginPageExtractor does in Swift, so a fixture is also a golden sample of
// the shape. Run: node scripts/make-fixtures.mjs
import { readFileSync, writeFileSync, readdirSync, existsSync, mkdirSync } from "node:fs";
import { join, basename } from "node:path";
import YAML from "yaml";

function frontmatter(text) {
  const m = text.match(/^---\n([\s\S]*?)\n---\n?([\s\S]*)$/);
  if (!m) return { meta: {}, body: text };
  return { meta: YAML.parse(m[1]) ?? {}, body: m[2] };
}

function normaliseNode(node) {
  if (!node) return null;
  if (node.leaf) return { leaf: node.leaf._0 ?? node.leaf };
  if (node.split) {
    return {
      split: {
        direction: node.split.direction,
        fractions: node.split.fractions,
        children: node.split.children.map(normaliseNode),
      },
    };
  }
  return null;
}

function layoutTabs(layoutJson) {
  if (!layoutJson) return [];
  const tabs = typeof layoutJson === "string" ? JSON.parse(layoutJson) : layoutJson;
  return tabs.map((t) => ({
    id: t.id,
    name: t.displayName ?? t.templateId,
    openItems: t.openItems ?? [],
    tree: normaliseNode(t.layoutTree?.root),
  }));
}

function workflowOf(raw) {
  if (!raw) return null;
  return {
    slug: raw.slug,
    name: raw.name,
    description: raw.description,
    stages: (raw.stages ?? []).map((s) => ({
      name: s.name,
      ordinal: s.ordinal,
      isInitial: !!s.is_initial,
      isTerminal: !!s.is_terminal,
      entryPrompt: s.entry_prompt ?? "",
      entryGate: s.entry_gate ?? undefined,
      icon: s.icon,
      colorLight: s.color_light,
      colorDark: s.color_dark,
      model: s.model,
      provider: s.provider,
    })),
    transitions: (raw.transitions ?? []).map((t) => ({ from: t.from, to: t.to, description: t.description ?? "" })),
    stageRules: (raw.stage_rules ?? []).map((r) => ({ stage: r.stage, kind: r.kind, pattern: r.pattern, action: r.action })),
  };
}

function convert(raw, extra) {
  const m = raw.manifest;
  const mcps = new Map();
  const noteMcp = (x) => {
    if (!x || mcps.has(x.id)) return;
    mcps.set(x.id, {
      id: x.id,
      title: x.title ?? x.id,
      description: x.description ?? "",
      kind: x.url ? "url" : "extension",
      url: x.url,
      tools: x.tools ?? [],
    });
  };
  const workflows = new Map((raw.workflows ?? []).map((w) => [w.slug, w]));
  const sessions = (raw.sessions ?? []).map((s) => {
    (s.session_mcps ?? []).forEach(noteMcp);
    return {
      id: s.id,
      name: s.name,
      icon: s.icon,
      description: s.description ?? workflows.get(s.workflow)?.description,
      sortOrder: s.sort_order,
      args: (s.args ?? []).map((a) => ({
        key: a.key,
        label: a.label,
        type: a.type,
        required: !!a.required,
        placeholder: a.placeholder,
        options: a.options,
      })),
      intent: (raw.intents ?? []).filter((i) => i.type_id === s.id).map((i) => ({ id: i.id, title: i.title, params: i.params ?? [] }))[0],
      layout: layoutTabs(s.layout_json),
      sessionSkills: s.session_skills ?? [],
      sessionMcps: (s.session_mcps ?? []).map((x) => x.id),
      widgets: (s.widgets ?? []).filter((w) => w.startsWith("widget:")).map((w) => w.slice("widget:".length)),
      workflow: workflowOf(workflows.get(s.workflow)),
    };
  });
  const widgets = (raw.widgets ?? []).map((w) => {
    (w.mcps ?? []).forEach(noteMcp);
    return {
      id: w.id,
      title: w.title,
      description: w.description,
      icon: w.icon,
      skills: w.skills ?? [],
      mcps: (w.mcps ?? []).map((x) => x.id),
      media: (w.media ?? []).map((x) => ({ type: x.type, url: x.url, alt: x.alt, caption: x.caption })),
      actions: w.actions ?? [],
    };
  });
  const skills = Object.entries(raw.skills ?? {}).map(([path, text]) => {
    const { meta, body } = frontmatter(text);
    return { name: meta.name ?? basename(join(path, "..")), description: meta.description ?? "", body: body.trim() };
  });
  return {
    plugin: {
      id: m.name,
      name: extra.name,
      version: m.version,
      tagline: extra.tagline,
      description: raw.description ?? m.description ?? "",
      icon: extra.icon,
      color: extra.color,
      media: extra.media ?? [],
      repository: extra.repository,
      keywords: m.keywords ?? [],
      requires: m.requires ?? [],
      sdkVersion: m.sdk_version,
      runtime: m.runtime,
      size: extra.size,
    },
    publisher: extra.publisher ?? null,
    sessions,
    widgets,
    skills,
    mcps: [...mcps.values()],
    permissions: (m.permissions ?? []).map((p) => ({ name: p.name, reason: p.reason, target: p.target, access: p.access })),
    fileAccess: (m.file_access ?? []).map((f) => ({ path: f.path, mode: f.mode, reason: f.reason })),
    appGroups: m.app_groups ?? [],
    versions: extra.versions ?? [{ version: m.version, sdk: m.sdk_version }],
  };
}

function readJsonDir(dir) {
  return existsSync(dir) ? readdirSync(dir).filter((f) => f.endsWith(".json")).map((f) => ({ file: f, json: JSON.parse(readFileSync(join(dir, f), "utf8")) })) : [];
}

function readPluginFolder(dir) {
  const manifest = YAML.parse(readFileSync(join(dir, "plugin.yaml"), "utf8"));
  const sessions = readJsonDir(join(dir, "session-types")).map((x) => x.json);
  const workflows = readJsonDir(join(dir, "workflows")).map((x) => ({ slug: basename(x.file, ".json"), ...x.json }));
  const intents = readJsonDir(join(dir, "intents")).map((x) => x.json);
  const widgets = existsSync(join(dir, "widgets"))
    ? readdirSync(join(dir, "widgets"))
        .filter((w) => existsSync(join(dir, "widgets", w, "widget.yaml")))
        .map((w) => {
          const y = YAML.parse(readFileSync(join(dir, "widgets", w, "widget.yaml"), "utf8"));
          return { id: y.id ?? w, title: y.title ?? w, description: y.description, icon: y.icon, skills: y.skills ?? [], mcps: y.mcps ?? [], media: y.media ?? [], actions: y.actions ?? [] };
        })
    : [];
  const skills = {};
  if (existsSync(join(dir, "skills"))) {
    for (const s of readdirSync(join(dir, "skills"))) {
      const p = join(dir, "skills", s, "SKILL.md");
      if (existsSync(p)) skills[`skills/${s}/SKILL.md`] = readFileSync(p, "utf8");
    }
  }
  return { manifest, sessions, workflows, intents, widgets, skills, description: manifest.description?.replace(/\s+/g, " ").trim() };
}

mkdirSync("fixtures", { recursive: true });

const rc = JSON.parse(readFileSync("scripts/sources/release-captain.raw.json", "utf8"));
writeFileSync(
  "fixtures/release-captain.json",
  JSON.stringify(
    convert(rc, {
      name: "Release Captain",
      tagline: "Ship app releases with evidence and confidence.",
      icon: "paperplane",
      color: "#285d66",
      publisher: { displayName: "Northstar Tools" },
      repository: "https://github.com/northstar-tools/release-captain",
      size: "14 MB",
      versions: [{ version: "2.3.0", sdk: "4.0.0", date: "2026-12-01", size: "14 MB", notes: "Rollout Watch compares a rollout with its baseline." }],
    }),
    null,
    2,
  ) + "\n",
);

const pluginsDir = process.env.WORK42_PLUGINS_DIR ?? join("..", "..", "work42-plugins");
const linearDir = join(pluginsDir, "linear42");
if (existsSync(linearDir)) {
  writeFileSync(
    "fixtures/linear42.json",
    JSON.stringify(
      convert(readPluginFolder(linearDir), {
        name: "linear42",
        tagline: "The Linear-native task lifecycle for Work42.",
        icon: "checklist",
        color: "#5e5ce6",
        publisher: { displayName: "Work42" },
        repository: "https://github.com/Work42-Ai/work42-plugins",
      }),
      null,
      2,
    ) + "\n",
  );
} else {
  console.warn(`skipped linear42: ${linearDir} not found`);
}
console.log("fixtures written");
