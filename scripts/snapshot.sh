#!/bin/sh
# One shared, always-fresh copy of the Photos database, to query with sqlite3. Prints its path.
#
#   sh snapshot.sh                      the shared snapshot (use this)
#   sh snapshot.sh DEST [LIBRARY]       the same, plus a symlink at DEST/Photos.sqlite
#   sh snapshot.sh --pin DEST [LIBRARY] a private frozen copy, only for comparing before and after
#
# Why a copy at all: even a read-only connection to the live Photos.sqlite writes its -shm file.
# Why one copy: it is an APFS clone, instant and nearly free, but only on the library's own disk.
# On another volume `cp -c` quietly makes a real copy (4+ GB for a big library), so every caller
# shares one clone next to the library's disk, re-cloned only when Photos has changed something.
# The write-ahead log is folded in, so the snapshot is one read-only file with no -wal to go stale.
#
# Needs Full Disk Access for the app that started this. Without it, the last shared snapshot is
# used if there is one, and stderr says how old it is.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/event.sh"
event_start snapshot

PIN=
[ "${1:-}" = --pin ] && { PIN=1; shift; }
DEST=${1:-}
LIB=${2:-"${PHOTOS_LIBRARY:-$HOME/Pictures/Photos Library.photoslibrary}"}
SRC="$LIB/database/Photos.sqlite"
case "$DEST" in *.photoslibrary*) echo "refusing to write inside a photo library" >&2; event_end false InsideLibrary; exit 1;; esac
[ -n "$PIN" ] && [ -z "$DEST" ] && { echo "usage: snapshot.sh --pin DEST [LIBRARY]" >&2; exit 2; }

ROOT=${PHOTO_SKILL_CACHE:-"$HOME/Library/Caches/photo-skill"}
DIR="$ROOT/snapshot-$(printf %s "$LIB" | cksum | cut -d' ' -f1)"
SNAP="$DIR/Photos.sqlite"

# Photos commits through the write-ahead log, so the main file alone can look unchanged for days.
witness() {
  stat -f '%i %m %z' "$SRC" 2>/dev/null || return 1
  stat -f '%i %m %z' "$SRC-wal" 2>/dev/null || echo no-wal
}

clone_to() {  # clone_to DIR: leaves DIR/Photos.sqlite as one read-only file and prints the witness
  for _ in 1 2 3; do
    rm -f "$1/Photos.sqlite" "$1/Photos.sqlite-wal" "$1/Photos.sqlite-shm"
    before=$(witness) || return 1
    cp -c "$SRC" "$1/Photos.sqlite" 2>/dev/null || return 1
    [ ! -e "$SRC-wal" ] || cp -c "$SRC-wal" "$1/Photos.sqlite-wal" 2>/dev/null || return 1
    [ "$before" = "$(witness)" ] || continue   # Photos wrote between the two files: go again
    # synchronous=off: the clone is disposable, and flushing 4 GB can take over a minute.
    sqlite3 "$1/Photos.sqlite" "pragma synchronous=off; pragma journal_mode=delete;" >/dev/null || return 1
    rm -f "$1/Photos.sqlite-shm" "$1/Photos.sqlite-wal"
    [ "$(sqlite3 "$1/Photos.sqlite" "select count(*)>=0 from (select 1 from ZASSET limit 1)")" = 1 ] || return 1
    chmod 444 "$1/Photos.sqlite"
    printf '%s\n' "$before"
    return 0
  done
  echo "Photos kept writing while the snapshot was taken; try again in a minute" >&2
  return 1
}

if [ -n "$PIN" ]; then
  mkdir -p "$DEST"
  if [ "$(stat -f %d "$DEST")" != "$(stat -f %d "$LIB")" ]; then
    echo "$DEST is not on the library's disk, so this would be a full copy. Pin it on that disk instead." >&2
    event_end false PinOtherVolume; exit 1
  fi
  clone_to "$DEST" >/dev/null || { echo "could not copy $SRC (Full Disk Access?)" >&2; event_end false NoAccess; exit 1; }
  event_end true "" '"mode":"pin"'
  echo "$DEST/Photos.sqlite"
  exit 0
fi

mkdir -p "$DIR"
mode=reused
now=$(witness) || now=
if [ ! -e "$SNAP" ] || [ -z "$now" ] || [ "$now" != "$(cat "$DIR/witness" 2>/dev/null)" ]; then
  mode=cloned
  tmp=$(mktemp -d "$DIR/tmp.XXXXXX")
  trap 'rm -rf "$tmp"' EXIT
  if seen=$(clone_to "$tmp"); then
    # Renaming is atomic, and sessions still reading the old snapshot keep their open file.
    mv -f "$tmp/Photos.sqlite" "$SNAP"
    printf '%s\n' "$seen" > "$DIR/witness"
    date '+%Y-%m-%d %H:%M' > "$DIR/taken"
  elif [ -e "$SNAP" ]; then
    mode=stale
    echo "WARNING: can't read the Photos library (Full Disk Access?); using the snapshot from $(cat "$DIR/taken")" >&2
  else
    echo "can't read $SRC: give the app that runs this Full Disk Access (System Settings → Privacy & Security → Full Disk Access)" >&2
    event_end false NoAccess; exit 1
  fi
fi

if [ -n "$DEST" ]; then
  mkdir -p "$DEST"
  rm -f "$DEST/Photos.sqlite" "$DEST/Photos.sqlite-wal" "$DEST/Photos.sqlite-shm"
  ln -s "$SNAP" "$DEST/Photos.sqlite"
  event_end true "" "\"mode\":\"$mode\""
  echo "$DEST/Photos.sqlite"
else
  event_end true "" "\"mode\":\"$mode\""
  echo "$SNAP"
fi
