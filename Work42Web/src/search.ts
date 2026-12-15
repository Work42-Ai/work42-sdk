import type { PluginPageData } from "./plugin-page-data";

/** The words a plugin is searched by: name, id, tagline, summary, publisher, keywords, session names and widget titles. */
export function searchTerms(d: PluginPageData): string[] {
  const text = [
    d.plugin.name,
    d.plugin.id,
    d.plugin.tagline,
    d.plugin.description,
    d.publisher?.displayName ?? "",
    ...d.plugin.keywords,
    ...d.sessions.map((s) => s.name),
    ...d.widgets.map((w) => w.title),
  ].join(" ");
  return text.toLowerCase().split(/[^a-z0-9]+/).filter(Boolean);
}

/** Plugins matching `query`: every word typed is the start of some term of the plugin. An empty query matches everything. */
export function searchPlugins<T extends PluginPageData>(query: string, plugins: T[]): T[] {
  const words = query.toLowerCase().split(/[^a-z0-9]+/).filter(Boolean);
  if (!words.length) return plugins;
  return plugins.filter((p) => {
    const terms = searchTerms(p);
    return words.every((w) => terms.some((t) => t.startsWith(w)));
  });
}
