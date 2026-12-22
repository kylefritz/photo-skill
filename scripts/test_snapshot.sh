#!/bin/sh
# Tests snapshot.sh against a throwaway fake library. usage: sh test_snapshot.sh
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'chmod -R u+rwx "$T"; rm -rf "$T"' EXIT
export PHOTO_SKILL_CACHE="$T/cache" SKILL_EVENTS_DIR="$T/events" PHOTOS_LIBRARY="$T/L.photoslibrary"
DB="$PHOTOS_LIBRARY/database/Photos.sqlite"
mkdir -p "$PHOTOS_LIBRARY/database" "$T/events"
snap() { sh "$HERE/snapshot.sh" "$@"; }
is() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1: got '$2', want '$3'"; exit 1; }; }
rows() { sqlite3 "$1" "select count(*) from ZASSET"; }
mode() { tail -1 "$T/events/apple-photos.jsonl" | sed 's/.*"mode":"\([a-z]*\)".*/\1/'; }

# A writer that stays open, so rows sit in the -wal exactly as they do while Photos runs.
mkfifo "$T/in"
sqlite3 "$DB" < "$T/in" > "$T/out" & exec 3> "$T/in"
sql() { echo "$1 select 'done$2';" >&3; until grep -q "done$2" "$T/out"; do sleep 0.05; done; }
sql "pragma journal_mode=wal; pragma wal_autocheckpoint=0; create table ZASSET(id); insert into ZASSET values(1);" 1

P=$(snap);                        is "includes rows still in the write-ahead log" "$(rows "$P")" 1
is "one file, no -wal or -shm" "$(ls "$(dirname "$P")" | tr '\n' ' ')" "Photos.sqlite taken witness "
A=$(stat -f %i "$P"); snap >/dev/null
is "reused when nothing changed" "$(stat -f %i "$P") $(mode)" "$A reused"
sql "insert into ZASSET values(2);" 2
is "refreshed when only the -wal changed" "$(rows "$(snap)") $(mode)" "2 cloned"
snap "$T/a" >/dev/null; snap "$T/b" >/dev/null
is "DEST is a link to the shared one" "$(readlink "$T/a/Photos.sqlite")" "$(readlink "$T/b/Photos.sqlite")"
sqlite3 "$P" "insert into ZASSET values(9)" 2>/dev/null && r=wrote || r=refused
is "snapshot is read-only" "$r" refused
snap --pin "$T/pin" >/dev/null; sql "insert into ZASSET values(3);" 3; snap >/dev/null
is "a pinned copy stays frozen" "$(rows "$T/pin/Photos.sqlite") $(rows "$P")" "2 3"
snap "$PHOTOS_LIBRARY/x" 2>/dev/null && r=allowed || r=refused
is "never writes in a library" "$r" refused
chmod 000 "$PHOTOS_LIBRARY/database"
is "no access: falls back to the last snapshot" "$(rows "$(snap 2>"$T/warn")") $(mode) $(grep -c WARNING "$T/warn")" "3 stale 1"
snap "$T/c" "$T/none.photoslibrary" >/dev/null 2>&1 && r=ok || r=failed
is "no library and no snapshot: fails" "$r" failed
chmod 755 "$PHOTOS_LIBRARY/database"; exec 3>&-
rm -rf "$T/events"; snap >/dev/null
is "logging never creates its folder" "$([ -d "$T/events" ] && echo made || echo none)" none
