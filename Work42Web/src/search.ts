import type { PluginPageData } from "./plugin-page-data";

/** The text a plugin is searched in: name, id, tagline, summary, publisher, keywords, session names, their stage names and widget titles. */
export function searchText(d: PluginPageData): string {
  return [
    d.plugin.name,
    d.plugin.id,
    d.plugin.tagline,
    d.plugin.description,
    d.publisher?.displayName ?? "",
    ...d.plugin.keywords,
    ...d.sessions.map((s) => s.name),
    ...d.sessions.flatMap((s) => s.workflow?.stages.map((st) => st.name) ?? []),
    ...d.widgets.map((w) => w.title),
  ]
    .join(" ")
    .toLowerCase();
}

/** The words of a plugin's search text (kept for hosts that index words). */
export function searchTerms(d: PluginPageData): string[] {
  return searchText(d).split(/\s+/).filter(Boolean);
}

/** Plugins matching `query`: every whitespace-separated term appears somewhere in the plugin's text. An empty query matches everything. */
export function searchPlugins<T extends PluginPageData>(query: string, plugins: T[]): T[] {
  const words = query.toLowerCase().split(/\s+/).filter(Boolean);
  if (!words.length) return plugins;
  return plugins.filter((p) => {
    const text = searchText(p);
    return words.every((w) => text.includes(w));
  });
}
