import { afterEach, describe, expect, it } from "vitest";
import "../src/index";

afterEach(() => {
  document.body.innerHTML = "";
  document.documentElement.removeAttribute("style");
});

function mountChip(): HTMLElement {
  const chip = document.createElement("w42-chip");
  chip.textContent = "Local";
  document.body.appendChild(chip);
  return chip.shadowRoot!.querySelector<HTMLElement>(".chip")!;
}

describe("theme switching", () => {
  it("restyles a component when the host swaps its token values", () => {
    const inner = mountChip();

    document.documentElement.style.setProperty("--w42-chip-fill", "rgb(1, 2, 3)");
    const first = getComputedStyle(inner).backgroundColor;

    document.documentElement.style.setProperty("--w42-chip-fill", "rgb(9, 8, 7)");
    const second = getComputedStyle(inner).backgroundColor;

    expect(first).toBe("rgb(1, 2, 3)");
    expect(second).toBe("rgb(9, 8, 7)");
  });

  it("follows the accent the host provides", () => {
    const button = document.createElement("w42-pill-button");
    button.setAttribute("variant", "primary");
    document.body.appendChild(button);
    const control = button.shadowRoot!.querySelector<HTMLElement>(".c")!;

    document.documentElement.style.setProperty("--w42-accent", "rgb(242, 106, 33)");
    const orange = getComputedStyle(control).backgroundColor;
    document.documentElement.style.setProperty("--w42-accent", "rgb(0, 122, 255)");
    const blue = getComputedStyle(control).backgroundColor;

    expect(orange).toBe("rgb(242, 106, 33)");
    expect(blue).toBe("rgb(0, 122, 255)");
  });
});
