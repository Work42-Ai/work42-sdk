import { define, render } from "../define";
import type { PermissionDecl, PluginPageData } from "../plugin-page-data";
import { esc, symbol } from "../util";
import { DataElement, headingCss } from "./base";

/** `run-commands` becomes `Run commands`. */
function words(name: string): string {
  const text = name.replace(/[-_]+/g, " ").trim();
  return text.charAt(0).toUpperCase() + text.slice(1);
}

const permissionIcons: Record<string, string> = {
  "run-commands": "terminal",
  "screen-recording": "circle-dot",
  notifications: "bell",
  automation: "settings",
  "files-and-folders": "folder",
};

function dateOf(value?: string): string | undefined {
  if (!value) return undefined;
  const d = new Date(value.length === 10 ? `${value}T00:00:00` : value);
  return Number.isNaN(d.getTime()) ? value : d.toLocaleDateString("en-US", { month: "short", day: "numeric", year: "numeric" });
}

/**
 * `<w42-whats-new>`: the shown version (a "Current package" chip, the SDK it was built with, its date and size), its release notes, and the
 * earlier published versions in a disclosure. Rows without data are left out.
 */
export class W42WhatsNew extends DataElement<PluginPageData> {
  protected paint(): void {
    const d = this.data;
    if (!d) return;
    const current = d.versions.find((v) => v.version === d.plugin.version) ?? d.versions[0];
    const previous = d.versions.filter((v) => v !== current);
    const sdk = current?.sdk ?? d.plugin.sdkVersion;
    const published = dateOf(current?.date);
    const size = current?.size ?? d.plugin.size;
    const notes = current?.notes;
    render(
      this,
      `:host { display: block; }
       ${headingCss}
       .cur { display: flex; justify-content: space-between; align-items: flex-start; gap: var(--w42-space-6); flex-wrap: wrap; padding: var(--w42-space-5) 0; border-bottom: 1px solid var(--w42-separator); }
       .cur h3 { font-size: 23px; font-weight: 400; letter-spacing: -0.02em; }
       .chip { margin-left: var(--w42-space-2); padding: 3px 8px; border-radius: 5px; background: var(--w42-chip-fill); font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); color: var(--w42-text-secondary); vertical-align: middle; }
       .sdk { margin-top: var(--w42-space-1); }
       .facts { display: flex; gap: var(--w42-space-8); font-size: var(--w42-font-size-small); color: var(--w42-text-tertiary); }
       .facts span { display: flex; flex-direction: column; gap: 6px; }
       .facts em { font-style: normal; font-size: 15px; color: var(--w42-text-secondary); }
       .notes { padding: var(--w42-space-5) 0; font-size: 13px; line-height: 1.65; }
       .notes .label { text-transform: uppercase; font-size: var(--w42-listing-meta-size); }
       .notes p { margin: var(--w42-space-2) 0 0; color: var(--w42-text-secondary); }
       w42-disclosure { border-top: 1px solid var(--w42-separator); }
       .prev { padding: 0 0 var(--w42-space-4); }
       .prev h3 { font-size: var(--w42-font-size-body); font-weight: 600; margin-top: var(--w42-space-4); }
       .prev p { margin: 4px 0 0; font-size: var(--w42-font-size-small); color: var(--w42-text-secondary); line-height: 1.6; }
       .prev .meta { font-family: var(--w42-font-mono); }`,
      `${
        current
          ? `<div class="cur"><div><h3>${esc(current.version)}<span class="chip">Current package</span></h3>${sdk ? `<p class="muted sdk">Built with SDK ${esc(sdk)}</p>` : ""}</div>
               ${published || size ? `<div class="facts">${published ? `<span>Published<em>${esc(published)}</em></span>` : ""}${size ? `<span>Size<em>${esc(size)}</em></span>` : ""}</div>` : ""}</div>`
          : ""
      }
       ${notes ? `<div class="notes"><span class="label">Release notes</span><p>${esc(notes)}</p></div>` : ""}
       ${
         previous.length
           ? `<w42-disclosure><span slot="summary">Previous published versions · ${previous.length}</span><div class="prev">${previous
               .map((v) => {
                 const meta = [v.date, v.size, v.sdk ? `SDK ${v.sdk}` : ""].filter(Boolean).join(" · ");
                 return `<h3>${esc(v.version)}</h3>${meta ? `<p class="meta">${esc(meta)}</p>` : ""}${v.notes ? `<p>${esc(v.notes)}</p>` : ""}`;
               })
               .join("")}</div></w42-disclosure>`
           : ""
       }`,
    );
  }
}

/**
 * `<w42-information>`: the Information band. Publisher, what the plugin can do on the Mac, requirements, version, source and tags, each
 * only when the page has the data for it. Fires `w42-search` with `{ query }` when a tag is chosen and `w42-jump` for the permission details.
 */
export class W42Information extends DataElement<PluginPageData> {
  protected paint(): void {
    const d = this.data;
    if (!d) return;
    const p = d.plugin;
    const current = d.versions.find((v) => v.version === p.version) ?? d.versions[0];
    const oldest = [...d.versions].filter((v) => v.date).sort((a, b) => (a.date! < b.date! ? -1 : 1))[0];
    const publisher = d.publisher;

    // What the plugin can do on the Mac (actions) and which files and data it touches, each with the reason the publisher gave.
    const item = (label: string, reason: string | undefined, detail: string | undefined, icon?: string) =>
      `<div class="perm">${symbol(icon) ? `<span class="ic" aria-hidden="true">${symbol(icon)}</span>` : ""}<b>${esc(label)}</b>${
        reason || detail ? `<p>${esc([reason, detail].filter(Boolean).join(" "))}</p>` : ""
      }</div>`;
    const actions = d.permissions
      .filter((x: PermissionDecl) => x.name !== "files-and-folders")
      .map((x) => item(words(x.name), x.reason, x.target, permissionIcons[x.name]))
      .join("");
    const files = [
      ...d.permissions.filter((x) => x.name === "files-and-folders").map((x) => item("Files & Folders", x.reason, x.target, "folder")),
      ...d.fileAccess.map((f) =>
        item(f.mode === "read-write" ? "Read & write files" : f.mode.includes("write") ? "Write files" : "Read files", f.reason, f.path, f.mode.includes("write") ? "hard-drive" : "file-text"),
      ),
      ...d.appGroups.map((g) => item("Shared app group", undefined, g, "users")),
    ].join("");
    const actionsHtml = actions ? `<section id="privacy" class="c3"><h3>Permission actions</h3><div class="perms">${actions}</div></section>` : "";
    const filesHtml = files ? `<section id="files" class="c3 tall"><h3>Files &amp; data</h3><div class="perms">${files}</div></section>` : "";

    const requires = p.requires.length ? p.requires : [];
    const requirements =
      p.sdkVersion || requires.length
        ? `<section id="requirements" class="c2"><h3>Requirements</h3>${p.sdkVersion ? `<p>Work42 SDK ${esc(p.sdkVersion)}+</p>` : ""}${requires
            .map((id) => `<p>Requires <a href="/plugins/${encodeURIComponent(id)}" data-plugin="${esc(id)}">${esc(id)} plugin ↗</a></p>`)
            .join("")}</section>`
        : "";

    const rows: [string, string][] = [["Version", esc(p.version)]];
    if (oldest?.date) rows.push(["Released on", esc(dateOf(oldest.date) ?? "")]);
    if (current?.date) rows.push(["Last updated", esc(dateOf(current.date) ?? "")]);
    if (publisher) rows.push(["Publisher", `<a data-jump="publisher">${esc(publisher.displayName)}</a>`]);
    if (p.license) rows.push(["License", esc(p.license)]);
    rows.push(["Unique Identifier", `<code>${esc(p.id)}</code>`]);

    const source = p.repository
      ? `<section id="source" class="c2"><h3>Source</h3><a href="${esc(p.repository)}" target="_blank" rel="noopener">${esc(p.repository.replace(/^https?:\/\/(www\.)?github\.com\//, "").replace(/\/$/, ""))} ↗</a></section>`
      : "";
    const tags = p.keywords.length
      ? `<section id="tags" class="c1"><h3>Tags</h3><div class="chips">${p.keywords.map((k) => `<a class="chip" href="/plugins?q=${encodeURIComponent(k)}" data-tag="${esc(k)}">${esc(k)}</a>`).join("")}</div></section>`
      : "";

    const root = render(
      this,
      `:host { display: block; }
       ${headingCss}
       .grid { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); grid-auto-flow: row dense; gap: 40px 32px; align-items: start; }
       .c1 { grid-column: 1; } .c2 { grid-column: 2; } .c3 { grid-column: 3; } .tall { grid-row: span 2; }
       .perms { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 24px 20px; }
       .perm b { display: block; font-size: 16px; font-weight: 400; color: var(--w42-text-primary); }
       .perm p { margin: 8px 0 0; font-size: 13px; line-height: 1.6; color: var(--w42-text-secondary); overflow-wrap: anywhere; }
       .perm .ic { display: inline-flex; width: 20px; margin-right: 8px; color: var(--w42-text-secondary); vertical-align: middle; }
       section { min-width: 0; padding: 24px 0 0; border-top: 1px solid var(--w42-separator); }
       h3 { margin: 0 0 20px; font-family: var(--w42-font-mono); font-size: 11px; font-weight: 400; line-height: 1.5; letter-spacing: 0.03em; text-transform: uppercase; color: var(--w42-accent); }
       p { margin: 12px 0; font-size: 13px; line-height: 1.7; color: var(--w42-text-secondary); }
       a { color: var(--w42-accent); text-decoration: none; cursor: pointer; } a:hover { text-decoration: underline; }
       a:focus-visible, .link:focus-visible { outline: 2px solid var(--w42-focus-ring); outline-offset: 2px; }
       code { font-family: var(--w42-font-mono); font-size: 11px; overflow-wrap: anywhere; }
       .who { display: flex; align-items: center; gap: 12px; font-size: 17px; color: var(--w42-text-primary); }
       .av { display: grid; place-items: center; width: 44px; height: 44px; border-radius: 12px; background: var(--w42-elevated); color: var(--w42-text-secondary); font-size: var(--w42-font-size-small); overflow: hidden; }
       .av img { width: 100%; height: 100%; object-fit: cover; }
       .tiny { font-size: 12px; }
       dl { display: grid; grid-template-columns: 95px 1fr; gap: 16px 8px; margin: 0; font-size: 12px; }
       dt { font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); color: var(--w42-text-tertiary); } dd { margin: 0; overflow-wrap: anywhere; }
       .group + .group { margin-top: 16px; padding-top: 16px; }
       .group h5 { margin: 0 0 12px; font-family: var(--w42-font-mono); font-size: 11px; font-weight: 400; letter-spacing: 0.03em; text-transform: uppercase; color: var(--w42-accent); }
       .row { display: flex; align-items: center; gap: 12px; min-height: 48px; } .row small { display: block; font-size: var(--w42-listing-meta-size); color: var(--w42-text-tertiary); overflow-wrap: anywhere; }
       .rl { font-size: 12px; color: var(--w42-text-primary); } .ic { width: 20px; display: inline-flex; color: var(--w42-text-secondary); }
       .link { all: unset; cursor: pointer; margin-top: 12px; font-size: 12px; color: var(--w42-accent); }
       .chips { display: flex; flex-wrap: wrap; gap: 8px; }
       .chip { padding: 5px 8px; border: 1px solid var(--w42-separator); border-radius: 5px; font-family: var(--w42-font-mono); font-size: var(--w42-listing-meta-size); color: var(--w42-text-secondary); }
       @media (max-width: 1000px) { .grid { grid-template-columns: repeat(2, minmax(0, 1fr)); } .c1, .c2, .c3 { grid-column: auto; } .tall { grid-row: auto; } }
       @media (max-width: 760px) { .grid { grid-template-columns: 1fr; gap: 32px 24px; } .perms { grid-template-columns: 1fr; } }`,
      `<div class="grid">
         ${
           publisher
             ? `<section id="publisher-info" class="c1" tabindex="-1"><h3>Publisher</h3><div class="who"><span class="av">${publisher.avatarURL ? `<img src="${esc(publisher.avatarURL)}" alt="">` : esc(publisher.displayName.trim().charAt(0).toUpperCase())}</span><span>${esc(publisher.displayName)}</span></div>${
                 publisher.teamId ? `<p class="tiny">Developer ID Team ID<br><code>${esc(publisher.teamId)}</code></p>` : ""
               }</section>`
             : ""
         }
         ${requirements}${actionsHtml}
         <section class="c1"><h3>Version</h3><dl>${rows.map(([k, v]) => `<dt>${esc(k)}</dt><dd>${v}</dd>`).join("")}</dl></section>
         ${source}${filesHtml}${tags}
       </div>`,
    );
    root.querySelectorAll<HTMLElement>("[data-tag]").forEach((a) =>
      a.addEventListener("click", (e) => {
        e.preventDefault();
        this.emit("w42-search", { query: a.dataset.tag });
      }),
    );
    root.querySelectorAll<HTMLElement>("[data-plugin]").forEach((a) =>
      a.addEventListener("click", (e) => {
        e.preventDefault();
        this.emit("w42-open", { id: a.dataset.plugin });
      }),
    );
    root.querySelector("[data-jump]")?.addEventListener("click", () => {
      const target = root.getElementById("publisher-info");
      target?.scrollIntoView?.({ block: "start" });
      target?.focus({ preventScroll: true });
    });
  }
}

define("w42-whats-new", W42WhatsNew);
define("w42-information", W42Information);
