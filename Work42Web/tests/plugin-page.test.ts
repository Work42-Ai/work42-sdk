import { readFileSync } from "node:fs";
import { beforeEach, describe, expect, it } from "vitest";
import { gateWords, W42PluginPage, W42PluginSearch, W42WorkflowGraph } from "../src/index";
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
    data.sessions.forEach((s, i) => {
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

  it("shows Installed and disables the button for an installed plugin", () => {
    const el = page(data, 'status="installed"');
    const button = el.shadowRoot!.querySelector("w42-plugin-header w42-pill-button")!;
    expect(button.textContent).toBe("Installed");
    expect(button.hasAttribute("disabled")).toBe(true);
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

describe("gateWords", () => {
  it("explains and/or/exists/equals gates", () => {
    expect(gateWords(undefined)).toMatch(/any time/);
    const g = JSON.stringify({ and: [{ op: "exists", namespace: "plan", key: "spec" }, { op: "equals", namespace: "qa", key: "verdict", value: "PASS" }] });
    expect(gateWords(g)).toBe('plan/spec is set and qa/verdict equals "PASS"');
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
    card.shadowRoot!.querySelector<HTMLElement>("a")!.click();
    expect(opened).toBe("linear42");
  });

  it("carries the marketplace headline", () => {
    expect(text(search())).toContain("Plugins for the way you work.");
  });
});
