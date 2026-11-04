#!/bin/sh
# Contact sheets for Photos UUIDs read on stdin: local_files.py | sheets.py, in one command.
# usage: sqlite3 SNAPSHOT "select ZUUID ..." | sh uuid_sheets.sh OUT_DIR [LIBRARY]
# UUIDs with no local file (not even a preview) are listed in OUT_DIR/missing.txt; report that count.
set -eu
OUT=${1:?usage: uuid_sheets.sh OUT_DIR [LIBRARY]}
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$OUT"
python3 -I "$HERE/local_files.py" ${2:+"$2"} 2>"$OUT/missing.txt" \
  | uv run --no-project --with pillow python -I "$HERE/sheets.py" "$OUT" -
n=$(grep -c '^MISSING' "$OUT/missing.txt" || true)
echo "$n uuids had no local file (see $OUT/missing.txt)"
