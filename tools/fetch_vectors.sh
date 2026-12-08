#!/bin/sh
# mach68 -- fetch the single-step tests for the 68000: build/vec/m68000/v1/*.json.bin.
#
# They are not kept in this repository (182 MB). The harnesses read the
# files as they come (the set's own binary format), so nothing is converted.
# The commit is pinned so that a result can be repeated.
# Sources: SST-68K (github.com/SingleStepTests/m68000, MIT licence).
set -e
COMMIT=64b253116a3de04aaac4346c43680960dc9b67e5
DST=${VEC_DIR:-build/vec/m68000}
mkdir -p build/vec
if [ ! -d "$DST/.git" ]; then
    git clone -q https://github.com/SingleStepTests/m68000 "$DST"
fi
git -C "$DST" fetch -q origin "$COMMIT" 2>/dev/null || true
git -C "$DST" checkout -q "$COMMIT"
echo "m68000: $(ls "$DST"/v1/*.json.bin | wc -l) files at $(git -C "$DST" rev-parse --short HEAD)"
