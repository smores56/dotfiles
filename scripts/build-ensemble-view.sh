#!/bin/sh
# Builds the local OpenCode GUI plugin that opens the Ensemble dashboard in the
# desktop browser pane (and its panel fallback on web/mobile). The bundle is
# committed, so a fresh bootstrap needs no Bun; run this after changing src/ or
# the package manifest.
set -eu

root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
cd "$root/common/.config/opencode/plugins/ensemble-view"

bun install --frozen-lockfile
bun run build
