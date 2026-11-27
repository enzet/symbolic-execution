#!/bin/sh
# Build the timeline diagram as `output/timeline.pdf` and, if Inkscape is
# available, `output/timeline.svg` (with editable text).
set -e
cd "$(dirname "$0")/.."
mkdir -p output
lualatex \
    --interaction=nonstopmode \
    --halt-on-error \
    --output-directory=output \
    latex/timeline.tex >/dev/null \
    || { grep -A5 '^!' output/timeline.log; exit 1; }
echo "Written \`output/timeline.pdf\`."

INKSCAPE=$(command -v inkscape \
    || echo /Applications/Inkscape.app/Contents/MacOS/inkscape)
if [ -x "$INKSCAPE" ]; then
    "$INKSCAPE" output/timeline.pdf \
        --export-type=svg \
        --export-filename=output/timeline.svg \
        2>/dev/null
    echo "Written \`output/timeline.svg\`."
else
    echo "Skipping SVG: Inkscape not found."
fi
