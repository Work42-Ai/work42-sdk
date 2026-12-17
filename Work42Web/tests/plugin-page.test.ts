import { readFileSync } from "node:fs";
import { beforeEach, describe, expect, it } from "vitest";
import { gateWords, importablePieces, searchPlugins, W42Symbol, W42PluginPage, W42PluginSearch, W42WorkflowGraph } from "../src/index";
import type { PluginPageData } from "../src/index";

const load = (name: string): PluginPageData => JSON.parse(readFileSync(`fixtures/${name}.json`, "utf8"));
const fixtures: [string, PluginPageData][] = [
  ["release-captain", load("release-captain")],
  ["linear42", load("linear42")],
];

beforeEach(() => {
  document.body.innerHTML = "";
});

function page(data: PluginPageData, attrs = ""): W42PluginPage {
  const el = document.createElement("w42-plugin-page") as W42PluginPage;
  for (const m of attrs.matchAll(/(\S+)="([^"]*)"/g)) el.setAttribute(m[1], m[2]);
  el.data = data;
  document.body.append(el);
  return el;
}

const text = (el: Element): string => el.shadowRoot?.textContent ?? "";
/** The page lists session types by their `sortOrder`. */
const byOrder = <T extends { sortOrder?: number }>(sessions: T[]): T[] => [...sessions].sort((a, b) => (a.sortOrder ?? 0) - (b.sortOrder ?? 0));

describe.each(fixtures)("plugin page for %s", (_name, data) => {
  it("renders the header with the name, tagline and an install button", () => {
    const el = page(data);
    const header = el.shadowRoot!.querySelector("w42-plugin-header")!;
    expect(text(header)).toContain(data.plugin.name);
    expect(text(header)).toContain(data.plugin.tagline);
    const button = header.querySelector("w42-pill-button")!;
    expect(button.textContent).toBe("Get");
    expect(button.getAttribute("title")).toBe(`work42 plugin install ${data.plugin.id}`);
  });

  it("renders one section per session type with its workflow stages", () => {
    const el = page(data);
    const sections = el.shadowRoot!.querySelectorAll("w42-session-section");
    expect(sections.length).toBe(data.sessions.length);
    byOrder(data.sessions).forEach((s, i) => {
      expect(text(sections[i])).toContain(s.name);
      if (s.workflow) {
        const graph = sections[i].shadowRoot!.querySelector("w42-workflow-graph")!;
        expect(graph.shadowRoot!.querySelectorAll("button[data-i]").length).toBe(s.workflow.stages.length);
      }
    });
  });

  it("shows only the chosen view in widget mode", () => {
    const el = page(data, 'view="skills"');
    const root = el.shadowRoot!;
    expect(root.querySelector("w42-plugin-header")).toBeNull();
    expect(root.querySelector("w42-session-section")).toBeNull();
    expect(root.querySelectorAll("w42-skill-card").length).toBe(data.skills.length);
  });

  it("serves the Plugin widget's four tabs", () => {
    const section = (el: W42PluginPage) => el.shadowRoot!.querySelector("w42-session-section")!;
    const workflow = page(data, 'view="workflow"');
    expect(section(workflow).getAttribute("only")).toBe("workflow");
    expect(section(workflow).shadowRoot!.querySelector("w42-workflow-graph")).not.toBeNull();
    expect(section(workflow).shadowRoot!.querySelector("w42-session-layout")).toBeNull();

    const layout = page(data, 'view="layout"');
    expect(section(layout).shadowRoot!.querySelector("w42-workflow-graph")).toBeNull();
    expect(section(layout).shadowRoot!.querySelector("w42-session-layout")).not.toBeNull();

    const skills = page(data, 'view="skills"');
    expect(skills.shadowRoot!.querySelector("w42-session-section")).toBeNull();
    expect(skills.shadowRoot!.querySelector("w42-mcp-card") !== null || data.mcps.length === 0).toBe(true);

    const permissions = page(data, 'view="permissions"');
    const grid = permissions.shadowRoot!.querySelector("w42-info-grid")!;
    expect(grid.getAttribute("only")).toBe("permissions");
    expect(grid.shadowRoot!.querySelector("dl")).toBeNull();
  });

  it("shows Installed and disables the button for an installed plugin", () => {
    const el = page(data, 'status="installed"');
    const button = el.shadowRoot!.querySelector("w42-plugin-header w42-pill-button")!;
    expect(button.textContent).toBe("Installed");
    expect(button.hasAttribute("disabled")).toBe(true);
  });

  it("adds Remix and a remove icon with the CLI tooltip when asked", () => {
    const el = page(data, 'status="installed" remix="" removable=""');
    const buttons = Array.from(el.shadowRoot!.querySelectorAll("w42-plugin-header w42-pill-button"));
    expect(buttons.map((b) => b.textContent?.trim())).toContain("Remix");
    const remove = buttons.find((b) => b.getAttribute("title")?.startsWith("work42 plugin remove"))!;
    expect(remove.getAttribute("title")).toBe(`work42 plugin remove ${data.plugin.id}`);
    let removed = "";
    el.addEventListener("w42-remove", (e) => (removed = (e as CustomEvent<{ id: string }>).detail.id));
    (remove as HTMLElement).click();
    expect(removed).toBe(data.plugin.id);
  });

  it("escapes plugin text", () => {
    const evil = structuredClone(data);
    evil.plugin.name = '<img src=x onerror="boom()">';
    const el = page(evil);
    expect(el.shadowRoot!.querySelector("img[onerror]")).toBeNull();
    expect(el.shadowRoot!.querySelector("w42-plugin-header")!.shadowRoot!.querySelector("img[onerror]")).toBeNull();
  });
});

describe("workflow graph", () => {
  it("selects a stage and tells the host", () => {
    const wf = fixtures[0][1].sessions.find((s) => s.workflow)!.workflow!;
    const graph = document.createElement("w42-workflow-graph") as W42WorkflowGraph;
    graph.data = wf;
    document.body.append(graph);
    const seen: string[] = [];
    graph.addEventListener("w42-stage", (e) => seen.push((e as CustomEvent<{ name: string }>).detail.name));
    graph.shadowRoot!.querySelectorAll<HTMLButtonElement>("button[data-i]")[1].click();
    expect(seen).toEqual([[...wf.stages].sort((a, b) => a.ordinal - b.ordinal)[1].name]);
    const inspector = graph.shadowRoot!.querySelector("w42-stage-inspector")!;
    expect(text(inspector)).toContain(seen[0]);
  });
});

describe("workflow graph card (WOR-1118)", () => {
  const wf = fixtures[0][1].sessions.find((s) => s.workflow)!.workflow!;
  const graph = (w = wf): W42WorkflowGraph => {
    const el = document.createElement("w42-workflow-graph") as W42WorkflowGraph;
    el.data = w;
    document.body.append(el);
    return el;
  };
  const sorted = [...wf.stages].sort((a, b) => a.ordinal - b.ordinal);

  it("draws a card header, a stage card per stage and an edge with a focusable hit target per transition", () => {
    const root = graph().shadowRoot!;
    expect(root.querySelector(".toolbar")!.textContent!.replace(/\s+/g, " ")).toContain(`${wf.slug} / WORKFLOW PREVIEW`);
    expect(root.querySelector(".fit")!.textContent).toBe("Fit / reset view");
    expect(root.querySelectorAll("button.node").length).toBe(sorted.length);
    const hits = root.querySelectorAll(".edge-hit");
    expect(hits.length).toBe(wf.transitions.length);
    expect(hits[0].getAttribute("tabindex")).toBe("0");
    expect(hits[0].getAttribute("aria-label")).toContain("→");
    expect(root.querySelector(".graphlabel")!.textContent).toContain(`${sorted.length} STAGES / ${wf.transitions.length} DIRECTED TRANSITIONS`);
    expect(root.querySelector(".node small")!.textContent).toMatch(/START · /);
  });

  it("labels each edge in a tooltip on focus and puts it away on Escape", () => {
    const root = graph().shadowRoot!;
    const tip = root.querySelector<HTMLElement>(".tip")!;
    const hit = root.querySelector<SVGPathElement>(".edge-hit")!;
    expect(tip.hidden).toBe(true);
    hit.dispatchEvent(new Event("focus"));
    expect(tip.hidden).toBe(false);
    expect(tip.textContent).toContain("→");
    hit.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape" }));
    expect(tip.hidden).toBe(true);
  });

  it("opens a long workflow on its second stage and a short one on its first", () => {
    const pressed = (el: W42WorkflowGraph) => Array.from(el.shadowRoot!.querySelectorAll("button.node")).findIndex((b) => b.getAttribute("aria-pressed") === "true");
    expect(pressed(graph())).toBe(sorted.length >= 5 ? 1 : 0);
    document.body.innerHTML = "";
    const short = { ...wf, stages: sorted.slice(0, 3), transitions: [] };
    expect(pressed(graph(short))).toBe(0);
  });

  it("selects a stage through an outgoing transition button", () => {
    const el = graph();
    const inspector = el.shadowRoot!.querySelector("w42-stage-inspector")!;
    const out = inspector.shadowRoot!.querySelector<HTMLButtonElement>("button.out");
    if (!out) return;
    const target = out.dataset.to!;
    out.click();
    const next = el.shadowRoot!.querySelector("w42-stage-inspector")!;
    expect(next.shadowRoot!.querySelector(".title h3")!.textContent).toBe(target);
  });

  it("reads the entry conditions as nested lists and offers the raw ones", () => {
    const gated = sorted.find((s) => s.entryGate && s.entryGate.includes('"or"')) ?? sorted.find((s) => s.entryGate)!;
    const el = document.createElement("w42-stage-inspector") as HTMLElement & { data?: unknown };
    el.data = { stage: gated, workflow: wf };
    document.body.append(el);
    const gate = el.shadowRoot!.querySelector(".gate")!;
    expect(gate.textContent).toMatch(/set|equals/);
    expect(el.shadowRoot!.querySelector(".gate-more")!.textContent).toContain("Raw entry conditions");
  });

  it("always lists the three kinds of tools, with no-rules text and struck-through blocks", () => {
    const el = document.createElement("w42-stage-inspector") as HTMLElement & { data?: unknown };
    el.data = { stage: sorted[0], workflow: { ...wf, stageRules: [{ stage: sorted[0].name, kind: "edit", pattern: "**", action: "block" }] } };
    document.body.append(el);
    const box = el.shadowRoot!.querySelector("w42-disclosure.toolbox")!;
    expect(box.hasAttribute("open")).toBe(false);
    expect(box.querySelector("[slot=summary]")!.textContent).toContain("1 rule");
    const rows = Array.from(el.shadowRoot!.querySelectorAll(".tools .row .name")).map((n) => n.textContent);
    expect(rows).toEqual(["Edit files", "Commands", "MCP tools"]);
    expect(el.shadowRoot!.querySelector(".tp.block")!.textContent).toBe("Block: **");
    expect(el.shadowRoot!.textContent).toContain("No stage-specific rules");
  });

  it("moves the session setup under the workflow, open", () => {
    const el = page(fixtures[0][1]);
    const section = el.shadowRoot!.querySelector("w42-session-section")!;
    const setup = section.shadowRoot!.querySelector("w42-workflow-graph > w42-disclosure.setup")!;
    expect(setup.getAttribute("slot")).toBe("setup");
    expect(setup.hasAttribute("open")).toBe(true);
    expect(setup.textContent).toContain("Start action");
    expect(section.shadowRoot!.textContent).not.toContain("You provide");
  });
});

describe("layout, widgets, skills and MCPs (WOR-1119)", () => {
  const data = fixtures[0][1];
  const section = (el: W42PluginPage) => el.shadowRoot!.querySelector("w42-session-section")!;
  const layout = (el: W42PluginPage) => section(el).shadowRoot!.querySelector("w42-session-layout")!;

  it("draws the layout as a tablist whose tabs control one tabpanel", () => {
    const root = layout(page(data)).shadowRoot!;
    const tabs = Array.from(root.querySelectorAll<HTMLElement>('[role="tab"]'));
    expect(tabs.length).toBe(byOrder(data.sessions)[0].layout.length);
    const panel = root.querySelector('[role="tabpanel"]')!;
    expect(tabs[0].getAttribute("aria-controls")).toBe(panel.id);
    expect(panel.getAttribute("aria-labelledby")).toBe(tabs[0].id);
    expect(root.querySelector(".scroll")!.getAttribute("tabindex")).toBe("0");
    if (tabs.length > 1) {
      tabs[1].click();
      const next = layout(page(data));
      expect(next).toBeTruthy();
    }
  });

  it("lays widgets out as spec cards with skills and MCP servers", () => {
    const root = layout(page(data)).shadowRoot!;
    const tiles = root.querySelectorAll(".tile");
    expect(tiles.length).toBeGreaterThan(0);
    expect(root.textContent).toContain("Widget skills");
    expect(root.textContent).toContain("Built-in widget");
  });

  it("opens the + Widget popover with every widget of the session, and closes it on Escape", () => {
    const el = layout(page(data));
    const root = el.shadowRoot!;
    const pop = () => root.querySelector<HTMLElement>(".pop")!;
    expect(pop().hidden).toBe(true);
    root.querySelector<HTMLElement>(".add")!.click();
    expect(pop().hidden).toBe(false);
    expect(root.querySelector(".add")!.getAttribute("aria-expanded")).toBe("true");
    expect(pop().textContent).toContain("WIDGETS IN THIS SESSION");
    expect(pop().textContent).toContain("in layout");
    root.querySelector(".window")!.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
    expect(pop().hidden).toBe(true);
  });

  it("closes the popover on an outside click", () => {
    const root = layout(page(data)).shadowRoot!;
    root.querySelector<HTMLElement>(".add")!.click();
    document.body.click();
    expect(root.querySelector<HTMLElement>(".pop")!.hidden).toBe(true);
  });

  it("drops the plugin-wide Widgets, Skills and MCP grids but keeps them in the widget's tabs", () => {
    const web = page(data).shadowRoot!;
    expect(web.querySelector("w42-skill-card")).toBeNull();
    expect(web.querySelector("w42-mcp-card")).toBeNull();
    expect(web.querySelector("#skills, #mcps")).toBeNull();
    expect(page(data, 'view="skills"').shadowRoot!.querySelectorAll("w42-skill-card").length).toBe(data.skills.length);
  });

  it("lists under Also included only the widgets no layout places", () => {
    const loose = structuredClone(data);
    loose.widgets.push({ id: "loose", title: "Loose Widget", description: "Nobody lays me out.", skills: [], mcps: [], media: [], actions: [] });
    const also = page(loose).shadowRoot!.querySelector("#widgets.also")!;
    expect(also.querySelector("h2")!.textContent).toBe("Also included");
    expect(Array.from(also.querySelectorAll("h3")).map((h) => h.textContent)).toEqual(["Loose Widget"]);
    expect(page(data).shadowRoot!.querySelector("#widgets.also")).toBeNull();
  });

  it("shows session skills as chips and session MCPs as expandable entries", () => {
    const s = byOrder(data.sessions)[0];
    const root = section(page(data)).shadowRoot!;
    expect(root.querySelectorAll(".chip[data-skill]").length).toBe(s.sessionSkills.length);
    expect(root.querySelectorAll("details.mcp").length).toBe(s.sessionMcps.length);
  });

  it("opens the skill sheet from a chip, steps through files, toggles Markdown and lists who loads the skill", () => {
    const el = page(data);
    const sheet = el.shadowRoot!.querySelector("w42-skill-sheet") as HTMLElement & { current?: { name: string } };
    const chip = section(el).shadowRoot!.querySelector<HTMLElement>(".chip[data-skill]")!;
    chip.click();
    const root = sheet.shadowRoot!;
    expect(root.querySelector("dialog")!.hasAttribute("open")).toBe(true);
    expect(sheet.current!.name).toBe(chip.dataset.skill);
    expect(root.querySelector(".bar")!.textContent).toContain("SKILL.md");
    expect(root.querySelector(".foot")!.textContent).toContain("Loaded by");
    const before = root.querySelector(".bar span")!.textContent;
    root.querySelector<HTMLElement>("[data-raw]")!.click();
    expect(sheet.shadowRoot!.querySelector("pre")!.textContent).toContain("name:");
    const next = sheet.shadowRoot!.querySelector<HTMLButtonElement>('[data-step="1"]')!;
    if (!next.disabled) {
      next.click();
      expect(sheet.shadowRoot!.querySelector(".bar span")!.textContent).not.toBe(before);
    }
    sheet.shadowRoot!.querySelector<HTMLElement>("[data-close]")!.click();
    expect(sheet.shadowRoot!.querySelector("dialog")!.hasAttribute("open")).toBe(false);
  });

  it("opens the sheet on the first file from 'All N skill files'", () => {
    const el = page(data);
    const sheet = el.shadowRoot!.querySelector("w42-skill-sheet") as HTMLElement & { current?: { name: string } };
    const link = el.shadowRoot!.querySelector<HTMLElement>("[data-all-skills]")!;
    expect(link.textContent).toBe(`All ${data.skills.length} skill files ↗`);
    link.click();
    expect(sheet.current!.name).toBe(data.skills[0].name);
  });
});

describe("What's New, Information and accessibility (WOR-1120)", () => {
  const rc = fixtures[0][1];
  const withVersions = (): PluginPageData => {
    const d = structuredClone(rc);
    d.versions = [
      { version: d.plugin.version, date: "2026-12-08", size: "14 MB", sdk: "4.0.0", notes: "Added the emergency path.", visibility: "public" },
      { version: "2.2.0", date: "2026-11-20", size: "13 MB", sdk: "4.0.0", notes: "Added build evidence." },
    ];
    return d;
  };
  const info = (d: PluginPageData) => page(d).shadowRoot!.querySelector("w42-information")!.shadowRoot!;

  it("shows the current package with its SDK, date, size and notes, and earlier versions in a disclosure", () => {
    const root = page(withVersions()).shadowRoot!.querySelector("w42-whats-new")!.shadowRoot!;
    expect(root.querySelector(".cur")!.textContent).toContain("Current package");
    expect(root.querySelector(".cur")!.textContent).toContain("Built with SDK 4.0.0");
    expect(root.querySelector(".facts")!.textContent).toContain("Dec 8, 2026");
    expect(root.querySelector(".notes")!.textContent).toContain("Added the emergency path.");
    expect(root.querySelector("w42-disclosure")!.textContent).toContain("Previous published versions · 1");
    expect(root.querySelector(".prev")!.textContent).toContain("2.2.0");
  });

  it("leaves out What's New rows it has no data for", () => {
    const bare = withVersions();
    bare.versions = [{ version: bare.plugin.version }];
    delete bare.plugin.size;
    delete bare.plugin.sdkVersion;
    const root = page(bare).shadowRoot!.querySelector("w42-whats-new")!.shadowRoot!;
    expect(root.querySelector(".facts")).toBeNull();
    expect(root.querySelector(".notes")).toBeNull();
    expect(root.querySelector("w42-disclosure")).toBeNull();
    expect(root.textContent).not.toContain("Built with SDK");
  });

  it("draws the Information grid: publisher, access, requirements, version, source and tags", () => {
    const d = withVersions();
    d.plugin.requires = ["github"];
    d.plugin.repository = "https://github.com/example/release-captain";
    d.plugin.keywords = ["release", "ci"];
    d.permissions = [{ name: "run-commands", reason: "Runs xcodebuild." }, { name: "files-and-folders", reason: "Saves reports.", target: "~/Documents/RC", access: "read-write" }];
    d.fileAccess = [{ path: "~/.config/rc", mode: "read", reason: "Reads settings." }];
    d.appGroups = ["TEAM.com.example.rc"];
    const root = info(d);
    expect(root.querySelector("#publisher-info")!.textContent).toContain(d.publisher!.displayName);
    expect(root.querySelector("#privacy")!.textContent).toContain("Run commands");
    expect(root.querySelector("#files")!.textContent).toContain("Shared app group");
    expect(root.querySelector("#requirements")!.textContent).toContain(`Work42 SDK ${d.plugin.sdkVersion}+`);
    expect(root.querySelector("#requirements a")!.getAttribute("href")).toBe("/plugins/github");
    expect(root.querySelector("dl")!.textContent).toContain("Released on");
    expect(root.querySelector("#source a")!.textContent).toContain("example/release-captain");
    expect(root.querySelectorAll("#tags .chip").length).toBe(2);
    expect(root.querySelector("#privacy")!.textContent).toContain("Runs xcodebuild.");
    expect(root.querySelector("#files")!.textContent).toContain("Saves reports. ~/Documents/RC");
  });

  it("a tag runs a marketplace search", () => {
    const d = withVersions();
    d.plugin.keywords = ["release"];
    const el = page(d).shadowRoot!.querySelector("w42-information") as HTMLElement;
    let query = "";
    el.addEventListener("w42-search", (e) => (query = (e as CustomEvent<{ query: string }>).detail.query));
    el.shadowRoot!.querySelector<HTMLElement>("[data-tag]")!.click();
    expect(query).toBe("release");
  });

  it("hides what the page has no data for: publisher, profile, commit, repository, requirements, access", () => {
    const d = withVersions();
    d.publisher = null;
    delete d.plugin.repository;
    delete d.plugin.sdkVersion;
    d.plugin.requires = [];
    d.plugin.keywords = [];
    d.permissions = [];
    d.fileAccess = [];
    d.appGroups = [];
    const root = info(d);
    for (const id of ["#publisher-info", "#privacy", "#requirements", "#source", "#tags"]) expect(root.querySelector(id), id).toBeNull();
    expect(root.querySelector("#files")).toBeNull();
    expect(root.textContent).not.toContain("View publisher profile");
    expect(root.textContent).not.toContain("Last commit");
    expect(root.querySelector("dl")!.textContent).toContain("Unique Identifier");
  });

  it("keeps access rows that have no reason and shows the target alone", () => {
    const d = withVersions();
    d.permissions = [{ name: "notifications", reason: "" }, { name: "automation", reason: "", target: "com.apple.mail" }];
    d.fileAccess = [];
    d.appGroups = [];
    const root = info(d);
    expect(root.querySelector("#privacy")!.textContent).toContain("Notifications");
    expect(root.querySelector("#privacy")!.textContent).toContain("com.apple.mail");
  });

  it("a disclosure names its body, hides it from the tab order while closed and honours reduced motion", () => {
    const el = document.createElement("w42-disclosure");
    el.innerHTML = '<span slot="summary">More</span><p>Body</p>';
    document.body.append(el);
    const root = el.shadowRoot!;
    const head = root.querySelector(".head")!;
    expect(head.getAttribute("aria-controls")).toBe("body");
    expect(root.querySelector("#body")!.hasAttribute("inert")).toBe(true);
    head.dispatchEvent(new Event("click"));
    expect(root.querySelector("#body")!.hasAttribute("inert")).toBe(false);
    expect(head.getAttribute("aria-expanded")).toBe("true");
    expect(root.querySelector("style")!.textContent).toContain("prefers-reduced-motion");
  });

  it("every component that animates carries its own reduced-motion rule", () => {
    for (const tag of ["w42-card", "w42-pill-button", "w42-segmented", "w42-plugin-card", "w42-workflow-graph", "w42-plugin-page"]) {
      const el = document.createElement(tag);
      if (tag === "w42-plugin-card" || tag === "w42-workflow-graph" || tag === "w42-plugin-page") (el as HTMLElement & { data?: unknown }).data = tag === "w42-workflow-graph" ? rc.sessions.find((s) => s.workflow)!.workflow : rc;
      document.body.append(el);
      expect(el.shadowRoot!.querySelector("style")!.textContent, tag).toContain("prefers-reduced-motion");
    }
  });
});

describe("gateWords", () => {
  it("explains and/or/exists/equals gates", () => {
    expect(gateWords(undefined)).toMatch(/any time/);
    const g = JSON.stringify({ and: [{ op: "exists", namespace: "plan", key: "spec" }, { op: "equals", namespace: "qa", key: "verdict", value: "PASS" }] });
    expect(gateWords(g)).toBe('plan/spec is set and qa/verdict equals "PASS"');
  });
});

describe("hosts that serve no icon files", () => {
  it("show the plugin's initial on its tile and text on glyph-only buttons", () => {
    W42Symbol.enabled = false;
    try {
      const el = page(fixtures[0][1], 'status="installed" removable=""');
      const header = el.shadowRoot!.querySelector("w42-plugin-header")!;
      expect(header.shadowRoot!.querySelector(".tile .initial")!.textContent).toBe("R");
      expect(header.shadowRoot!.querySelector("w42-symbol")).toBeNull();
      expect(header.querySelector('w42-pill-button[title^="work42 plugin remove"]')!.textContent).toBe("Remove");
    } finally {
      W42Symbol.enabled = true;
    }
  });
});

describe("plugin page top (WOR-1117)", () => {
  const rc = fixtures[0][1];

  it("draws the hero with a linked publisher, the version and Get/Remix", () => {
    const el = page(rc, 'remix=""');
    const header = el.shadowRoot!.querySelector("w42-plugin-header")!;
    expect(header.shadowRoot!.querySelector(".by")!.textContent).toContain(`Version ${rc.plugin.version}`);
    expect(header.shadowRoot!.querySelector("[data-publisher]")!.textContent).toBe(rc.publisher!.displayName);
    expect(Array.from(header.querySelectorAll("w42-pill-button")).map((b) => b.textContent)).toEqual(["Get", "Remix"]);
    expect(header.querySelectorAll("w42-pill-button")[1].getAttribute("variant")).toBe("neutral");
  });

  it("shows six facts and each count jumps to its section", () => {
    const el = page(rc);
    const strip = el.shadowRoot!.querySelector("w42-facts-strip")!;
    const labels = Array.from(strip.shadowRoot!.querySelectorAll(".l")).map((l) => l.textContent);
    expect(labels).toEqual(["Sessions", "Widgets", "Skills", "Permissions", ...(rc.plugin.requires.length ? ["Needs"] : []), ...(rc.publisher ? ["Publisher"] : []), ...(rc.plugin.size ? ["Size"] : [])]);
    const seen: string[] = [];
    el.shadowRoot!.addEventListener("w42-jump", (e) => seen.push((e as CustomEvent<{ target: string }>).detail.target));
    strip.shadowRoot!.querySelector<HTMLElement>('[data-target="skills"]')!.click();
    expect(seen).toContain("skills");
  });

  it("hides Publisher and Size when the plugin has neither", () => {
    const bare = structuredClone(rc);
    bare.publisher = null;
    delete bare.plugin.size;
    bare.plugin.requires = [];
    const strip = page(bare).shadowRoot!.querySelector("w42-facts-strip")!;
    expect(Array.from(strip.shadowRoot!.querySelectorAll(".l")).map((l) => l.textContent)).toEqual(["Sessions", "Widgets", "Skills", "Permissions"]);
  });

  it("titles the description and gives every session a heading with its parts", () => {
    const el = page(rc);
    expect(el.shadowRoot!.querySelector("#overview h2")!.textContent).toBe("Description");
    expect(el.shadowRoot!.querySelector("#sessions h2")!.textContent).toBe("Sessions");
    const first = el.shadowRoot!.querySelector("w42-session-section")!;
    expect(first.shadowRoot!.querySelector(".head h2")!.textContent).toBe(byOrder(rc.sessions)[0].name);
    const headings = Array.from(first.shadowRoot!.querySelectorAll(".part-head h3")).map((h) => h.textContent);
    expect(headings[0]).toBe("Workflow");
    expect(first.shadowRoot!.querySelector(".part-sub a")!.getAttribute("href")).toBe("/docs/sdk/workflows/");
  });

  it("has a Sessions bar with the session picker and the part switcher, and marks what it scrolled to", () => {
    const el = page(rc);
    const root = el.shadowRoot!;
    const picks = Array.from(root.querySelectorAll<HTMLElement>("[data-pick] button"));
    expect(picks.map((b) => b.textContent)).toEqual(byOrder(rc.sessions).map((s) => s.name));
    expect(Array.from(root.querySelectorAll("[data-parts] button")).map((b) => b.textContent)).toEqual(["Workflow", "Layout & widgets", "Skills & MCPs"]);
    root.querySelector<HTMLElement>('[data-parts] button[data-part="layout"]')!.click();
    expect(root.querySelector('[data-parts] button[data-part="layout"]')!.getAttribute("aria-current")).toBe("location");
    if (picks.length > 1) {
      picks[1].click();
      expect(picks[1].getAttribute("aria-current")).toBe("location");
      expect(picks[0].getAttribute("aria-current")).toBeNull();
    }
  });

  it("leaves the bar out of the widget's tabs", () => {
    expect(page(rc, 'view="workflow"').shadowRoot!.querySelector(".bar")).toBeNull();
  });

  it("puts the media in a labelled, focusable rail with its count and arrows", () => {
    const withMedia = structuredClone(rc);
    withMedia.plugin.media = [
      { type: "image", url: "https://example.com/a.png", alt: "A", caption: "One" },
      { type: "image", url: "https://example.com/b.png", alt: "B", caption: "Two" },
    ];
    const rail = page(withMedia).shadowRoot!.querySelector("w42-media-rail")!;
    expect(rail.shadowRoot!.querySelector(".rail")!.getAttribute("tabindex")).toBe("0");
    expect(rail.shadowRoot!.querySelector(".foot small")!.textContent).toBe(`Inside ${rc.plugin.name} · 2 screenshots`);
    expect(rail.shadowRoot!.querySelectorAll("figure").length).toBe(2);
    expect(rail.shadowRoot!.querySelectorAll("button[data-dir]").length).toBe(2);
  });
});

describe("searchPlugins", () => {
  const all = fixtures.map(([, d]) => d);
  it("matches every term anywhere in names, publishers, sessions, stages and widgets", () => {
    expect(searchPlugins("", all).length).toBe(2);
    expect(searchPlugins("rel capt", all).map((p) => p.plugin.id)).toEqual(["release-captain"]);
    expect(searchPlugins("northstar", all).map((p) => p.plugin.id)).toEqual(["release-captain"]);
    const sessionName = all[1].sessions[0].name.split(/\s+/)[0].slice(0, 4);
    expect(searchPlugins(sessionName, all).map((p) => p.plugin.id)).toContain("linear42");
    // Anywhere in the text, not only at the start of a word.
    expect(searchPlugins("aptain", all).map((p) => p.plugin.id)).toEqual(["release-captain"]);
    // A stage name finds its plugin, and a term that is nowhere finds nothing.
    const stage = all[0].sessions.find((s) => s.workflow)!.workflow!.stages[0].name;
    expect(searchPlugins(stage, all).map((p) => p.plugin.id)).toContain("release-captain");
    expect(searchPlugins("release zzzz", all)).toEqual([]);
  });
});

describe("plugin search", () => {
  function search(): W42PluginSearch {
    const el = document.createElement("w42-plugin-search") as W42PluginSearch;
    el.setAttribute("statuses", JSON.stringify({ linear42: "installed" }));
    el.data = fixtures.map(([, d]) => d);
    document.body.append(el);
    return el;
  }

  it("lists every plugin and filters as you type", () => {
    const el = search();
    const cards = () => el.shadowRoot!.querySelectorAll("w42-plugin-card");
    expect(cards().length).toBe(2);
    const field = el.shadowRoot!.querySelector("w42-search")!;
    const input = field.shadowRoot!.querySelector("input")!;
    input.value = "release";
    input.dispatchEvent(new Event("input"));
    expect(cards().length).toBe(1);
    input.value = "zzzz";
    input.dispatchEvent(new Event("input"));
    expect(cards().length).toBe(0);
    expect(el.shadowRoot!.querySelector<HTMLElement>(".empty")!.hidden).toBe(false);
  });

  it("marks installed plugins and opens one on click", () => {
    const el = search();
    const card = Array.from(el.shadowRoot!.querySelectorAll("w42-plugin-card")).find((c) => c.getAttribute("status") === "installed")!;
    expect(text(card)).toContain("Installed");
    let opened = "";
    el.addEventListener("w42-open", (e) => (opened = (e as CustomEvent<{ id: string }>).detail.id));
    card.shadowRoot!.querySelector<HTMLElement>(".card")!.click();
    expect(opened).toBe("linear42");
  });

  it("counts the results, words the empty state with the query and clears the search from it", () => {
    const el = search();
    const root = el.shadowRoot!;
    const input = root.querySelector("w42-search")!.shadowRoot!.querySelector("input")!;
    expect(root.querySelector(".count")!.textContent).toBe("2 plugins");
    expect(root.querySelector(".results-heading")!.textContent).toContain("Made for your way of working");
    input.value = "release";
    input.dispatchEvent(new Event("input"));
    expect(root.querySelector(".count")!.textContent).toBe("1 plugin found");
    input.value = "zzzz";
    input.dispatchEvent(new Event("input"));
    expect(root.querySelector(".empty h2")!.textContent).toBe("No plugins match 'zzzz'");
    root.querySelector<HTMLButtonElement>(".empty button")!.click();
    expect(input.value).toBe("");
    expect(root.querySelectorAll("w42-plugin-card").length).toBe(2);
  });

  it("draws a card as the design does: one stage strip per session, counts, and Get apart from opening", () => {
    const el = search();
    const card = el.shadowRoot!.querySelector("w42-plugin-card")!;
    const root = card.shadowRoot!;
    const d = fixtures[0][1];
    expect(root.querySelectorAll(".workflow").length).toBe(d.sessions.length);
    const withStages = d.sessions.find((s) => s.workflow)!;
    expect(root.querySelectorAll(".strip")[0].querySelectorAll("i").length).toBe(withStages.workflow!.stages.length);
    const plural = (n: number, w: string) => `${n} ${w}${n === 1 ? "" : "s"}`;
    expect(root.querySelector(".counts")!.textContent).toBe(`${plural(d.sessions.length, "session")} · ${plural(d.widgets.length, "widget")}`);
    const seen: string[] = [];
    el.addEventListener("w42-open", () => seen.push("open"));
    el.addEventListener("w42-get", (e) => seen.push(`get:${(e as CustomEvent<{ id: string }>).detail.id}`));
    root.querySelector<HTMLElement>(".get")!.click();
    expect(seen).toEqual([`get:${d.plugin.id}`]);
  });

  it("lets the host draw the banner and drive the query (headless)", () => {
    document.body.innerHTML = "";
    const el = document.createElement("w42-plugin-search") as W42PluginSearch;
    el.setAttribute("headless", "");
    el.setAttribute("query", "release");
    el.data = fixtures.map(([, d]) => d);
    document.body.append(el);
    expect(el.shadowRoot!.querySelector(".hero")).toBeNull();
    expect(el.shadowRoot!.querySelectorAll("w42-plugin-card").length).toBe(1);
    let cleared = 0;
    el.addEventListener("w42-clear", () => cleared++);
    el.setAttribute("query", "zzzz");
    el.shadowRoot!.querySelector<HTMLButtonElement>(".empty button")!.click();
    expect(cleared).toBe(1);
  });

  it("shows the install-from-Git icon with its CLI tooltip only when given a hint", () => {
    expect(search().shadowRoot!.querySelector(".corner")).toBeNull();
    document.body.innerHTML = "";
    const el = document.createElement("w42-plugin-search") as W42PluginSearch;
    el.setAttribute("install-hint", "work42 plugin install <git-url or folder>");
    el.data = fixtures.map(([, d]) => d);
    document.body.append(el);
    expect(el.shadowRoot!.querySelector(".corner")!.getAttribute("title")).toBe("work42 plugin install <git-url or folder>");
  });

  it("carries the marketplace headline", () => {
    expect(text(search())).toContain("Plugins for the way you work.");
  });
});

describe("every icon has a match (WOR-1123)", () => {
  it("resolves every icon the components name and every icon the fixture plugins declare", async () => {
    const { isLucide } = await import("../src/components/symbol");
    const { readdirSync } = await import("node:fs");
    const unmatched: string[] = [];
    const check = (where: string, name: string | undefined) => {
      if (name && !isLucide(name)) unmatched.push(`${where}: ${name}`);
    };

    // Names written in the components: symbol("x"), widgetGlyph(w, "x"), `?? "x"` defaults and the built-in widget table.
    const { join } = await import("node:path");
    const dir = join(process.cwd(), "src", "components");
    for (const file of readdirSync(dir).filter((f) => f.endsWith(".ts"))) {
      const text = readFileSync(join(dir, file), "utf8");
      for (const m of text.matchAll(/(?:symbol\((?:[^)"]*\?\?\s*)?|widgetGlyph\([^)]*?,\s*)"([a-z0-9][a-z0-9.-]*)"/g)) check(file, m[1]);
      for (const m of text.matchAll(/\w+:\s*\["[A-Za-z ]+",\s*"([a-z0-9.-]+)"\]/g)) check(`${file} built-in`, m[1]);
      if (file === "information.ts") for (const m of text.matchAll(/\?\s*"([a-z0-9.-]+)"\s*:\s*"([a-z0-9.-]+)"\)/g)) (check(file, m[1]), check(file, m[2]));
      if (file === "information.ts") for (const m of text.matchAll(/^\s+(?:"[a-z-]+"|[a-z]+):\s*"([a-z0-9.-]+)",$/gm)) check(file, m[1]);
      for (const m of text.matchAll(/item\([^\n]*?"([a-z0-9.-]+)"\)\)/g)) check(file, m[1]);
    }

    // Names the real plugins declare, as the fixtures carry them.
    for (const [name, data] of fixtures) {
      check(`${name} plugin`, data.plugin.icon);
      for (const w of data.widgets) check(`${name} widget ${w.title}`, w.icon);
      for (const s of data.sessions) {
        check(`${name} session ${s.name}`, s.icon);
        for (const st of s.workflow?.stages ?? []) check(`${name} stage ${st.name}`, st.icon);
      }
    }
    expect(unmatched).toEqual([]);
  });

  it("knows Lucide names only: no other icon vocabulary is translated", async () => {
    const { isLucide } = await import("../src/components/symbol");
    expect(isLucide("git-pull-request")).toBe(true);
    expect(isLucide("arrow.triangle.pull")).toBe(false);
    expect(isLucide("doc.text")).toBe(false);
  });
});

describe("needed plugins (WOR-1124)", () => {
  const github = { id: "github", name: "GitHub", version: "1.2.6", publisher: "Work42", widgetTitles: ["GitHub PR", "GitHub PRs"], sessionNames: [] };
  const deep = (root: ParentNode, selector: string): Element[] => [
    ...root.querySelectorAll(selector),
    ...[...root.querySelectorAll("*")].flatMap((e) => (e.shadowRoot ? deep(e.shadowRoot, selector) : [])),
  ];

  it("shows a Needs section with a card per needed plugin, what it adds, and a NEEDS fact", () => {
    const d = structuredClone(fixtures[0][1]);
    d.plugin.requires = ["github"];
    const el = page(d, 'app=""');
    el.needs = [{ ...github, status: "installed" }, { id: "firebase", name: "Firebase", widgetTitles: ["Firebase Crashlytics"], sessionNames: [] }];
    const section = el.shadowRoot!.querySelector("#needs")!;
    expect(section.querySelectorAll(".ncard").length).toBe(2);
    expect(section.textContent).toContain("Widget · GitHub PR");
    expect(section.querySelector(".nstatus.have")!.textContent).toBe("Installed");
    expect(section.textContent).toContain(`Installs with ${d.plugin.name}`);
    const strip = el.shadowRoot!.querySelector("w42-facts-strip")!;
    expect(strip.shadowRoot!.textContent).toContain("Needs");
  });

  it("leaves the status out on the website, marks a plugin the catalog lacks, and opens a needed plugin's page", () => {
    const d = structuredClone(fixtures[0][1]);
    const el = page(d);
    el.needs = [github, { id: "ghost", name: "ghost", widgetTitles: [], sessionNames: [], missing: true }];
    const section = el.shadowRoot!.querySelector("#needs")!;
    expect(section.querySelectorAll(".nstatus.have, .nstatus.adds").length).toBe(0);
    expect(section.textContent).toContain("Not in the catalog");
    const opened: string[] = [];
    el.addEventListener("w42-open", (e) => opened.push((e as CustomEvent<{ id: string }>).detail.id));
    (section.querySelector("[data-need=github]") as HTMLElement).click();
    expect(opened).toEqual(["github"]);
    expect(deep(el.shadowRoot!, '[data-need="ghost"]').length).toBe(0);
  });

  it("has no Needs section when nothing is needed", () => {
    const el = page(structuredClone(fixtures[0][1]));
    el.needs = [];
    expect(el.shadowRoot!.querySelector("#needs")).toBeNull();
  });
});

describe("built from other plugins (WOR-1129)", () => {
  it("credits each plugin it copied from with a link to the original, its version, what was copied and whether it was edited", () => {
    const d = structuredClone(fixtures[0][1]);
    d.builtFrom = [
      { source: "github", version: "1.2.6", pieces: ["Session type · pr-review", "Widget · pr-list"], edited: true },
      { source: "jira", version: "0.4.0", pieces: ["Skill · issue-notes"], edited: false },
    ];
    const el = page(d);
    const section = el.shadowRoot!.querySelector("#built-from")!;
    expect(section.querySelectorAll(".bitem").length).toBe(2);
    expect(section.textContent).toContain("Session type · pr-review");
    expect(section.textContent).toContain("credit only");
    // Only the edited one carries the mark.
    expect(section.querySelectorAll(".nstatus").length).toBe(1);
    expect(section.querySelector(".bitem .nstatus")!.textContent).toBe("Edited");
    // It is attribution: the link opens the original's page, and nothing here installs.
    const opened: string[] = [];
    el.addEventListener("w42-open", (e) => opened.push((e as CustomEvent<{ id: string }>).detail.id));
    (section.querySelector("[data-source=github]") as HTMLElement).click();
    expect(opened).toEqual(["github"]);
    expect(section.textContent).not.toContain("Installs with");
  });

  it("has no Built from section when nothing was imported", () => {
    const el = page(structuredClone(fixtures[0][1]));
    expect(el.shadowRoot!.querySelector("#built-from")).toBeNull();
  });

  it("shows the licence in Information", () => {
    const d = structuredClone(fixtures[0][1]);
    d.plugin.license = "Apache-2.0";
    const info = page(d).shadowRoot!.querySelector("w42-information")! as HTMLElement;
    expect(info.shadowRoot!.textContent).toContain("License");
    expect(info.shadowRoot!.textContent).toContain("Apache-2.0");
  });
});

describe("import into your own plugin (WOR-1130)", () => {
  const pills = (el: HTMLElement) => [...deepAll(el.shadowRoot!, "w42-pill-button")];
  const deepAll = (root: ParentNode, selector: string): Element[] => [
    ...root.querySelectorAll(selector),
    ...[...root.querySelectorAll("*")].flatMap((e) => (e.shadowRoot ? deepAll(e.shadowRoot, selector) : [])),
  ];

  it("lists what can be imported: session types first, then the widgets and skills no session type already brings", () => {
    const d = structuredClone(fixtures[0][1]);
    const pieces = importablePieces(d);
    expect(pieces.filter((p) => p.kind === "session-type").map((p) => p.spec)).toEqual(d.sessions.map((s) => `session-type:${s.id}`));
    const inSessions = new Set(d.sessions.flatMap((s) => s.widgets));
    for (const p of pieces.filter((x) => x.kind === "widget")) expect(inSessions.has(p.spec.slice("widget:".length))).toBe(false);
    expect(new Set(pieces.map((p) => p.spec)).size).toBe(pieces.length);
  });

  it("offers Import into… only where the host asks for it, and sends the plugin with its pieces", () => {
    const d = structuredClone(fixtures[0][1]);
    const without = page(d);
    expect(pills(without).some((b) => b.textContent === "Import into…")).toBe(false);

    const el = page(d, 'import-into=""');
    const button = pills(el).find((b) => b.textContent === "Import into…") as HTMLElement | undefined;
    expect(button).toBeDefined();
    const heard: { id: string; pieces: { spec: string }[] }[] = [];
    el.addEventListener("w42-import", (e) => heard.push((e as CustomEvent).detail));
    button!.click();
    expect(heard.length).toBe(1);
    expect(heard[0].id).toBe(d.plugin.id);
    expect(heard[0].pieces.map((p) => p.spec)).toEqual(importablePieces(d).map((p) => p.spec));
  });

  it("offers nothing to import from a plugin with no session types, widgets or skills", () => {
    const d = structuredClone(fixtures[0][1]);
    d.sessions = [];
    d.widgets = [];
    d.skills = [];
    const el = page(d, 'import-into=""');
    expect(pills(el).some((b) => b.textContent === "Import into…")).toBe(false);
  });
});

describe("widget icons (WOR-1123)", () => {
  const png = "data:image/png;base64,iVBORw0KGgo=";

  it("shows a widget's own image wherever the page refers to it, else its Lucide icon", () => {
    const d = structuredClone(fixtures[0][1]);
    expect(d.widgets.length).toBeGreaterThan(0);
    d.widgets[0].iconImage = png;
    const el = page(d);
    // Walks every shadow root under the page: the glyph sits in the layout tab or the "Also included" card.
    const deep = (root: ParentNode, selector: string): Element[] => [
      ...root.querySelectorAll(selector),
      ...[...root.querySelectorAll("*")].flatMap((e) => (e.shadowRoot ? deep(e.shadowRoot, selector) : [])),
    ];
    expect(deep(el.shadowRoot!, `img[src="${png}"]`).length).toBeGreaterThan(0);
    // A widget without an image keeps drawing its icon.
    expect(deep(el.shadowRoot!, "w42-symbol").length).toBeGreaterThan(0);
  });

  it("refuses anything but a PNG data URI as the image", async () => {
    const { widgetGlyph } = await import("../src/util");
    expect(widgetGlyph({ iconImage: "https://evil.example/x.png", icon: "file" })).toContain("w42-symbol");
    expect(widgetGlyph({ iconImage: 'data:image/png;base64,AA"onerror="x' })).not.toContain("onerror");
    expect(widgetGlyph({ iconImage: png })).toContain("<img");
  });
});

describe("taglines (WOR-1121)", () => {
  it("keeps a plugin's own tagline, else the first sentence of its description, both cut to a fixed length", async () => {
    const { shortTagline, TAGLINE_MAX } = await import("../src/util");
    expect(shortTagline("Ship it.", "Long description here.")).toBe("Ship it.");
    expect(shortTagline("", "The built-in Task session. Provides the workflow and more.")).toBe("The built-in Task session.");
    const long = shortTagline("", "word ".repeat(80));
    expect(long.length).toBeLessThanOrEqual(TAGLINE_MAX);
    expect(long.endsWith("…")).toBe(true);
    expect(shortTagline(undefined, undefined)).toBe("");
  });

  it("the hero and a card show the short form, the description section the whole text", () => {
    const d = structuredClone(fixtures[0][1]);
    d.plugin.tagline = "";
    d.plugin.description = "A short first sentence. " + "More detail follows here. ".repeat(30);
    const el = page(d);
    const hero = el.shadowRoot!.querySelector("w42-plugin-header")!.shadowRoot!.querySelector(".tag")!.textContent;
    expect(hero).toBe("A short first sentence.");
    expect(el.shadowRoot!.querySelector("#overview p")!.textContent).toBe(d.plugin.description.replace(/\s+/g, " ").trim() === d.plugin.description ? d.plugin.description : d.plugin.description);
  });
});
