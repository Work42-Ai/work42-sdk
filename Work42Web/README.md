# @work42/web

Work42's design tokens and web components, shared by the website, the Work42 app and artifacts. One copy:
the website depends on this package by path, the app bundles `dist/work42-web.bundle.js`, and artifacts get the
same tokens.

## Tokens

`src/tokens.css` defines the `--w42-*` custom properties for light (`:root`) and dark (`:root.dark` or
`[data-theme="dark"]`): surfaces, text, accent, separators, chip and glass fills, type, spacing, radii, cards,
controls and motion. The colour names match the app's theme, so a host hands its current theme to the components
by setting the same properties on `:root`. The values in the file are the website's own default theme.

Rules the tests enforce:

- A component never contains a literal colour, and never a `var(--w42-x, fallback)`.
- Every token a component uses exists in `tokens.css`, and every colour token has a dark value.
- Liquid Glass is part of the set: `--w42-glass-fill|tint|stroke|shadow` and `--w42-capsule-tint|fg`, with a
  `.w42-glass` class and the same treatment inside each component's shadow root (translucent fill, backdrop blur,
  hairline, shadow; solid surface where the host cannot blur).

## Elements

| Tag | What it is |
| -- | -- |
| `w42-symbol` | An SF Symbol by name, tinted by `currentColor`. Glyph PNGs come from `W42Symbol.base` (`/_w42/sf/` by default). |
| `w42-disclosure` | A full-width row that opens a body; chevron turns 90° in 150 ms; fires `toggle`. |
| `w42-segmented` | Segments with a highlight that slides in 200 ms; fires `change`. |
| `w42-chip` | A small status label (`tone`: accent, success, warning, danger). |
| `w42-pill-button` | The capsule button (`variant`: primary, secondary, glass; `href`; `disabled`). |
| `w42-card` | The raised surface; `interactive` adds the hover lift. |

## Use from plain HTML

```html
<link rel="stylesheet" href="/dist/tokens.css" />
<script type="module" src="/dist/index.js"></script>

<w42-segmented value="workflow">
  <button data-value="workflow">Workflow</button>
  <button data-value="layout">Layout</button>
</w42-segmented>
<w42-pill-button variant="primary" href="work42://plugin/install?id=release-captain">Get</w42-pill-button>
```

## Use from React

Custom elements work as JSX tags; listen for events with a ref.

```tsx
import "@work42/web";
import "@work42/web/tokens.css";

function Views({ onChange }: { onChange: (view: string) => void }) {
  return (
    <w42-segmented
      value="workflow"
      ref={(el) => el?.addEventListener("change", (e) => onChange((e as CustomEvent).detail.value))}
    >
      <button data-value="workflow">Workflow</button>
      <button data-value="layout">Layout</button>
    </w42-segmented>
  );
}
```

## Develop

```bash
npm install
npm test          # Vitest + happy-dom
npm run typecheck
npm run build     # dist/index.js, dist/tokens.css, dist/work42-web.bundle.js
```
