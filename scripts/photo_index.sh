#!/bin/sh
# The private photo search index: one image-text embedding per photo, so photos can be found by
# description ("a red torii gate") or by example. Vectors stay on this Mac, in $PHOTO_INDEX_DIR
# (default ~/Library/Application Support/photo-skill/index), never in git.
#
# usage: sh photo_index.sh status
#        sh photo_index.sh build [FOLDER]            add new photos (Apple Photos, or a folder of images)
#        sh photo_index.sh search "TEXT" [TOP] [-- MORE index_search.py ARGS]
#        sh photo_index.sh like IDS.txt [TOP]         nearest to any of these example photos
#        sh photo_index.sh query ARGS...              index_search.py with your own flags (--text, --minus, --within...)
#        sh photo_index.sh install-nightly            update every night at 3:30 via launchd
#        sh photo_index.sh uninstall-nightly
# Env: PHOTO_INDEX_DIR, PHOTO_INDEX_MODEL (build only; search reads model.txt), PHOTOS_LIBRARY.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
DIR=${PHOTO_INDEX_DIR:-"$HOME/Library/Application Support/photo-skill/index"}
LIB=${PHOTOS_LIBRARY:-"$HOME/Pictures/Photos Library.photoslibrary"}
LABEL=local.photo-skill.index
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
WITH="--with torch --with transformers --with pillow --with pillow-heif --with numpy --with sentencepiece --with protobuf"
export PHOTO_INDEX_DIR="$DIR"
mkdir -p "$DIR"

uv_bin() { command -v uv || mise which uv 2>/dev/null; }
is_folder() { [ -f "$DIR/source.txt" ] && src=$(cat "$DIR/source.txt") && [ -d "$src" ] && case "$src" in *.photoslibrary) false;; esac; }
snap() { sh "$HERE/snapshot.sh" "$DIR/$1" "$LIB" >/dev/null && echo "$DIR/$1/Photos.sqlite"; }
search() {  # search ARGS... : adds the snapshot for a Photos index
  if is_folder; then "$(uv_bin)" run --no-project $WITH python -I "$HERE/index_search.py" "$@"
  else "$(uv_bin)" run --no-project $WITH python -I "$HERE/index_search.py" "$(snap snapshot-search)" "$@"; fi
}

cmd=${1:-status}
[ $# -gt 0 ] && shift
case "$cmd" in
status)
  n=$(cat "$DIR"/chunk_*.txt 2>/dev/null | wc -l | tr -d ' ')
  echo "index: $DIR ($n photos)"
  [ -f "$DIR/model.txt" ] && echo "model: $(cat "$DIR/model.txt")"
  [ -f "$DIR/source.txt" ] && echo "source: $(cat "$DIR/source.txt")"
  if launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; then echo "nightly: $LABEL at 3:30"
  else echo "nightly: not installed (photo_index.sh install-nightly)"; fi
  if [ -f "$DIR/index.log" ]; then echo "last log lines:"; tail -4 "$DIR/index.log"; fi
  ;;
build)
  # One lock shared with the nightly job, so two builds never write chunks at once.
  mkdir "$DIR/.build.lock" 2>/dev/null || { echo "a build is already running ($DIR/.build.lock)"; exit 0; }
  trap 'rmdir "$DIR/.build.lock"' EXIT
  if [ $# -gt 0 ]; then src=$1; else src=$(snap snapshot); fi
  "$(uv_bin)" run --no-project $WITH python -I "$HERE/index_build.py" "$src"
  ;;
search)
  q=${1:?usage: photo_index.sh search "TEXT" [TOP] [-- MORE ARGS]}; shift; top=60
  case "${1:-}" in ''|*[!0-9]*) ;; *) top=$1; shift ;; esac
  [ "${1:-}" = "--" ] && shift
  search --text "$q" --top "$top" "$@"
  ;;
like)
  f=${1:?usage: photo_index.sh like IDS.txt [TOP]}
  search --like "$f" --top "${2:-60}"
  ;;
query)
  search "$@"
  ;;
install-nightly)
  is_folder && { echo "this index is of a folder; re-run 'build FOLDER' when it changes instead"; exit 1; }
  uv=$(uv_bin) || { echo "uv not found; run setup.sh first" >&2; exit 1; }
  # launchd has a bare PATH and no working directory, so bake absolute paths in.
  cat > "$DIR/run_index.sh" <<EOF
#!/bin/sh
# Written by photo_index.sh install-nightly; re-run that to change it. Started by $LABEL.
set -eu
export PHOTO_INDEX_DIR="$DIR" PHOTOS_LIBRARY="$LIB"
echo "\$(date '+%Y-%m-%d %H:%M:%S') start"
mkdir "$DIR/.build.lock" 2>/dev/null || { echo "a build is already running; skipping"; exit 0; }
trap 'rmdir "$DIR/.build.lock"' EXIT
sh "$HERE/snapshot.sh" "$DIR/snapshot" "$LIB" >/dev/null
"$uv" run --no-project $WITH python -I "$HERE/index_build.py" "$DIR/snapshot/Photos.sqlite" 2>&1 \\
  | grep -v -e 'Loading weights' -e 'bos_token_id' -e 'eos_token_id' -e 'Redirects are currently' || true
echo "\$(date '+%Y-%m-%d %H:%M:%S') done"
EOF
  # launchd jobs don't get the terminal's Full Disk Access. This small launcher gets its own grant and
  # runs run_index.sh as its child. It's only built when missing, because a rebuild loses the grant.
  runner="$DIR/photo-index-runner"
  [ -x "$runner" ] || clang -O2 -o "$runner" "$HERE/index_runner.c"
  mkdir -p "$(dirname "$PLIST")"
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$runner</string></array>
  <key>EnvironmentVariables</key><dict><key>PHOTO_INDEX_DIR</key><string>$DIR</string></dict>
  <key>StartCalendarInterval</key><dict><key>Hour</key><integer>3</integer><key>Minute</key><integer>30</integer></dict>
  <key>StandardOutPath</key><string>$DIR/index.log</string>
  <key>StandardErrorPath</key><string>$DIR/index.log</string>
</dict>
</plist>
EOF
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
  echo "installed $LABEL (nightly at 3:30, log: $DIR/index.log)"
  echo "NEXT: give the launcher Full Disk Access. System Settings is opening on that page and Finder"
  echo "is showing the file: click +, choose photo-index-runner, turn it on. Then check with:"
  echo "  launchctl kickstart gui/$(id -u)/$LABEL   (then: sh photo_index.sh status)"
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles" 2>/dev/null || true
  open -R "$runner" 2>/dev/null || true
  ;;
uninstall-nightly)
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  rm -f "$PLIST"
  echo "removed $LABEL; the index itself is still in $DIR"
  ;;
*)
  sed -n '2,13p' "$0" >&2; exit 2 ;;
esac
