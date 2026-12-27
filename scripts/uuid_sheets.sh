#!/bin/sh
# Contact sheets for Photos UUIDs read on stdin: local_files.py | sheets.py, in one command.
# usage: sqlite3 SNAPSHOT "select ZUUID ..." | sh uuid_sheets.sh OUT_DIR [LIBRARY]
# Captions people typed on these photos are printed (up to 40) and saved in OUT_DIR/captions.tsv: read them.
# UUIDs with no local file (not even a preview) are listed in OUT_DIR/missing.txt; report that count.
set -eu
OUT=${1:?usage: uuid_sheets.sh OUT_DIR [LIBRARY]}
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/event.sh"
event_start sheets
trap '[ $? -eq 0 ] || event_end false Failed' EXIT
mkdir -p "$OUT"
cat > "$OUT/ids.txt"
python3 -I "$HERE/local_files.py" ${2:+"$2"} < "$OUT/ids.txt" 2>"$OUT/missing.txt" > "$OUT/files.txt"
n=$(grep -c '^MISSING' "$OUT/missing.txt" || true)
tiles=$(grep -c . "$OUT/files.txt" || true)
if [ "$tiles" -gt 0 ]; then
  uv run --no-project --with pillow python -I "$HERE/sheets.py" "$OUT" - < "$OUT/files.txt"
else
  echo "no photos to show"
fi
echo "$n uuids had no local file (see $OUT/missing.txt)"
if python3 -I "$HERE/captions.py" ${2:+--library "$2"} < "$OUT/ids.txt" > "$OUT/captions.tsv" 2>"$OUT/captions.log"; then
  echo "captions: $(cat "$OUT/captions.log") (see $OUT/captions.tsv)"
  head -40 "$OUT/captions.tsv"
else
  echo "captions NOT read: $(tail -1 "$OUT/captions.log")" >&2
fi
event_end true "" "\"tiles\":$tiles,\"missing\":$n"
