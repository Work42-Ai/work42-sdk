import { beforeEach, describe, expect, it } from "vitest";
import { tags, W42Symbol } from "../src/index";

beforeEach(() => {
  document.body.innerHTML = "";
});

function mount(html: string): HTMLElement {
  const host = document.createElement("div");
  host.innerHTML = html;
  document.body.appendChild(host);
  return host.firstElementChild as HTMLElement;
}

describe("registration", () => {
  it("defines every tag once", () => {
    for (const tag of tags) expect(customElements.get(tag), tag).toBeDefined();
  });

  it("renders a shadow root with a style element for every tag", () => {
    for (const tag of tags) {
      const el = mount(`<${tag}></${tag}>`);
      expect(el.shadowRoot, tag).not.toBeNull();
      expect(el.shadowRoot!.querySelector("style"), tag).not.toBeNull();
    }
  });
});

describe("w42-symbol", () => {
  it("masks the named Lucide icon from the configured base", () => {
    W42Symbol.base = "/glyphs/";
    const el = mount(`<w42-symbol name="git-pull-request"></w42-symbol>`);
    const span = el.shadowRoot!.querySelector<HTMLElement>(".s")!;
    expect(span.style.getPropertyValue("--_sym")).toBe(`url("/glyphs/git-pull-request.svg")`);
    W42Symbol.base = "/_w42/lucide/";
  });

  it("maps a legacy SF Symbol name, and its .fill variant, to a Lucide icon", () => {
    const el = mount(`<w42-symbol name="arrow.triangle.pull"></w42-symbol>`);
    expect(el.shadowRoot!.querySelector<HTMLElement>(".s")!.style.getPropertyValue("--_sym")).toContain("/git-pull-request.svg");
    const filled = mount(`<w42-symbol name="doc.text.fill"></w42-symbol>`);
    expect(filled.shadowRoot!.querySelector<HTMLElement>(".s")!.style.getPropertyValue("--_sym")).toContain("/file-text.svg");
  });

  it("updates when the name changes", () => {
    const el = mount(`<w42-symbol name="lock"></w42-symbol>`);
    el.setAttribute("name", "globe");
    const span = el.shadowRoot!.querySelector<HTMLElement>(".s")!;
    expect(span.style.getPropertyValue("--_sym")).toContain("globe.svg");
  });
});

describe("w42-disclosure", () => {
  it("opens and closes from its head, reports aria-expanded and fires toggle", () => {
    const el = mount(`<w42-disclosure><span slot="summary">Details</span>Body</w42-disclosure>`);
    const head = el.shadowRoot!.querySelector<HTMLButtonElement>(".head")!;
    const seen: boolean[] = [];
    el.addEventListener("toggle", (event) => seen.push((event as unknown as CustomEvent).detail.open));

    expect(head.getAttribute("aria-expanded")).toBe("false");
    head.click();
    expect(el.hasAttribute("open")).toBe(true);
    expect(head.getAttribute("aria-expanded")).toBe("true");
    head.click();
    expect(el.hasAttribute("open")).toBe(false);
    expect(seen).toEqual([true, false]);
  });

  it("animates the chevron in 150 ms and the body height", () => {
    const el = mount(`<w42-disclosure></w42-disclosure>`);
    const css = el.shadowRoot!.querySelector("style")!.textContent!;
    expect(css).toContain("transform var(--w42-motion-fast)");
    expect(css).toContain("rotate(90deg)");
    expect(css).toContain("grid-template-rows var(--w42-motion)");
  });
});

describe("w42-segmented", () => {
  function segmented(): HTMLElement {
    const el = mount(
      `<w42-segmented value="a"><button data-value="a">A</button><button data-value="b">B</button><button data-value="c">C</button></w42-segmented>`,
    );
    // happy-dom does no layout: give each segment a width and a position so the highlight can be measured.
    Array.from(el.querySelectorAll<HTMLElement>("button")).forEach((button, index) => {
      Object.defineProperty(button, "offsetLeft", { value: index * 80, configurable: true });
      Object.defineProperty(button, "offsetWidth", { value: 80, configurable: true });
    });
    return el;
  }

  it("moves its highlight to the selected segment", () => {
    const el = segmented();
    (el as unknown as { select(v: string): void }).select("c");
    expect(el.getAttribute("value")).toBe("c");
    expect(el.style.getPropertyValue("--_x")).toBe("160px");
    expect(el.style.getPropertyValue("--_w")).toBe("80px");
  });

  it("selects on click, marks aria-selected and fires change", () => {
    const el = segmented();
    const seen: string[] = [];
    el.addEventListener("change", (event) => seen.push((event as CustomEvent).detail.value));
    el.querySelector<HTMLElement>('button[data-value="b"]')!.click();
    expect(seen).toEqual(["b"]);
    expect(el.querySelector('button[data-value="b"]')!.getAttribute("aria-selected")).toBe("true");
    expect(el.querySelector('button[data-value="a"]')!.getAttribute("aria-selected")).toBe("false");
  });

  it("slides in 200 ms", () => {
    const el = segmented();
    expect(el.shadowRoot!.querySelector("style")!.textContent).toContain("transform var(--w42-motion)");
  });
});

describe("w42-pill-button", () => {
  it("renders a button, or a link when it has an href", () => {
    expect(mount(`<w42-pill-button>Get</w42-pill-button>`).shadowRoot!.querySelector("button")).not.toBeNull();
    const link = mount(`<w42-pill-button href="work42://plugin/install?id=x">Get</w42-pill-button>`);
    expect(link.shadowRoot!.querySelector("a")?.getAttribute("href")).toBe("work42://plugin/install?id=x");
  });

  it("disables the native control", () => {
    const el = mount(`<w42-pill-button href="/x" disabled>Get</w42-pill-button>`);
    expect(el.shadowRoot!.querySelector("button")?.hasAttribute("disabled")).toBe(true);
    expect(el.shadowRoot!.querySelector("a")).toBeNull();
  });

  it("applies the Liquid Glass treatment for the glass variant", () => {
    const el = mount(`<w42-pill-button variant="glass">Install</w42-pill-button>`);
    const css = el.shadowRoot!.querySelector("style")!.textContent!;
    expect(css).toContain("backdrop-filter");
    expect(css).toContain("var(--w42-glass-fill)");
    expect(el.shadowRoot!.querySelector(".glass")).not.toBeNull();
  });
});
