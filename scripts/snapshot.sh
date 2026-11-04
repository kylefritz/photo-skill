#!/bin/sh
# APFS-clone the Photos database (+ -wal, -shm) into DEST so it can be queried with sqlite3.
# Never open the live Photos.sqlite: even a read-only connection writes its -shm file.
# usage: sh snapshot.sh DEST [LIBRARY]   (LIBRARY defaults to the system library)
# Needs Full Disk Access for the terminal app; without it cp fails with "Operation not permitted".
set -eu
DEST=${1:?usage: snapshot.sh DEST [LIBRARY]}
LIB=${2:-"$HOME/Pictures/Photos Library.photoslibrary"}
case "$DEST" in *.photoslibrary*) echo "refusing to write inside a photo library" >&2; exit 1;; esac
mkdir -p "$DEST"
# Clear the previous snapshot first: a stale -wal left beside a fresh Photos.sqlite gets replayed
# over it, and the snapshot silently returns old data.
rm -f "$DEST/Photos.sqlite" "$DEST/Photos.sqlite-wal" "$DEST/Photos.sqlite-shm"
for f in Photos.sqlite Photos.sqlite-wal Photos.sqlite-shm; do
  [ -e "$LIB/database/$f" ] && cp -c "$LIB/database/$f" "$DEST/$f"
done
echo "$DEST/Photos.sqlite"
