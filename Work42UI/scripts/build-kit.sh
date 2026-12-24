#!/bin/zsh
# Rebuild the precompiled kit stylesheet: Sources/Work42UI/Resources/kit/w42-kit-full.css
#
# w42-kit-full.css = Tailwind + Preline theme + Work42 theme + wk-* recipes, compiled against
# kit/safelist.html + kit/w42-safelist.css (+ kit/w42-gallery.html when present). It is THE stylesheet:
# every artifact page, markdown documents (file://) and the diagram overlay link this one file, and
# `artifact_set` refuses a class it does not define. Also writes kit/w42-kit-classes.txt, the class manifest
# (one class per line) that lint reads, so the two can never disagree.
#
# Tailwind binary: $WORK42_TAILWIND, else ../work42/app/Vendor/tailwindcss/tailwindcss
# (fetch it with work42/app/scripts/fetch-tailwind.sh), else `tailwindcss` on PATH.
set -euo pipefail

here="${0:A:h}"
kit="$here/../Sources/Work42UI/Resources/kit"

tw="${WORK42_TAILWIND:-}"
[[ -z "$tw" && -x "$here/../../../work42/app/Vendor/tailwindcss/tailwindcss" ]] && tw="$here/../../../work42/app/Vendor/tailwindcss/tailwindcss"
[[ -z "$tw" ]] && tw="$(command -v tailwindcss || true)"
if [[ -z "$tw" || ! -x "$tw" ]]; then
  echo "error: Tailwind CLI not found. Run work42/app/scripts/fetch-tailwind.sh or set WORK42_TAILWIND." >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
{
  echo '@import "tailwindcss" source(none);'
  echo "@source \"$kit/safelist.html\";"
  [[ -f "$kit/w42-gallery.html" ]] && echo "@source \"$kit/w42-gallery.html\";"
  echo "@import \"$kit/w42-kit.css\";"
  echo "@import \"$kit/w42-safelist.css\";"
} > "$work/input.css"

"$tw" -i "$work/input.css" -o "$kit/w42-kit-full.css" --minify
echo "wrote $kit/w42-kit-full.css ($(wc -c < "$kit/w42-kit-full.css") bytes)"

# The class manifest: every class name the sheet defines. Read the selector (the text before each `{`, after the
# last `;` or `}` so declarations in nested rules are skipped), never the declarations, then unescape.
python3 -I - "$kit/w42-kit-full.css" "$kit/w42-kit-classes.txt" <<'PY'
import re, sys
css = open(sys.argv[1], encoding="utf-8").read()
classes = set()
for m in re.finditer(r"([^{}]*)\{", css):
    prelude = re.split(r"[;}]", m.group(1))[-1].strip()
    if prelude.startswith("@"):
        continue
    for c in re.finditer(r"\.((?:\\.|[A-Za-z0-9_-])+)", prelude):
        classes.add(re.sub(r"\\(.)", r"\1", c.group(1)))
with open(sys.argv[2], "w", encoding="utf-8") as out:
    out.write("\n".join(sorted(classes)) + "\n")
print(f"wrote {sys.argv[2]} ({len(classes)} classes)")
PY
