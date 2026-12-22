#!/bin/sh
# Run the PhotoKit helper (photokit.swift) from any shell. Builds it once.
#
#   sh photokit.sh status                         the Photos permission, without asking for it
#   sh photokit.sh allow                          ask for it now; someone clicks Allow on the Mac's screen
#   sh photokit.sh download OUT_DIR < uuids.txt   full-resolution originals, from iCloud if needed
#   sh photokit.sh live OUT_DIR < uuids.txt       motion half of Live Photos
#   sh photokit.sh import ALBUM [FILE...]         | date | flags     WRITE to the library
#   sh photokit.sh build                          rebuild after photokit.swift changes (asks again)
#
# Why an app: macOS gives the Photos permission to whatever started the program. A shell under ssh,
# a multiplexer daemon or launchd is refused without a dialog. Launched with `open`, this app is its
# own program: click Allow once on the Mac's screen, and every session can use it from then on.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/event.sh"
APP=${PHOTO_HELPER_APP:-"$HOME/Library/Application Support/photo-skill/Photo Skill Helper.app"}
ID=${PHOTO_HELPER_ID:-co.kylefritz.photo-skill-helper}
CMD=${1:-}
[ -n "$CMD" ] || { echo "usage: photokit.sh status | allow | download OUT_DIR | live OUT_DIR | import ALBUM [FILE...] | date | flags | build" >&2; exit 2; }
case "$CMD" in status|allow|download|live|import|date|flags|build) ;; *) echo "unknown command: $CMD" >&2; exit 2;; esac
sum=$(shasum -a 256 < "$HERE/photokit.swift" | cut -d' ' -f1)

build() {
  C="$APP/Contents"
  mkdir -p "$C/MacOS"
  swiftc -O "$HERE/photokit.swift" -o "$C/MacOS/photokit"
  cat > "$C/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>Photo Skill Helper</string>
<key>CFBundleExecutable</key><string>photokit</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>NSPhotoLibraryUsageDescription</key><string>Downloads the photos you ask Claude for, and changes the library only when you ask it to.</string>
</dict></plist>
P
  codesign --force --sign "${PHOTO_HELPER_SIGN:--}" "$APP" 2>/dev/null
  printf '%s\n' "$sum" > "$(dirname "$APP")/helper.sha256"
  # A rebuilt app has a new signature; clear its old answer so macOS asks instead of refusing.
  tccutil reset Photos "$ID" >/dev/null 2>&1 || true
}

if [ "$CMD" = build ] || [ ! -x "$APP/Contents/MacOS/photokit" ]; then
  build
  [ "$CMD" != build ] || { echo "built $APP"; exit 0; }
elif [ "$sum" != "$(cat "$(dirname "$APP")/helper.sha256" 2>/dev/null)" ]; then
  echo "note: photokit.swift changed since the helper was built; 'photokit.sh build' updates it (it then needs Allow again)" >&2
fi

R=$(mktemp -d "${TMPDIR:-/tmp}/photokit.XXXXXX")
trap 'rm -rf "$R"' EXIT
touch "$R/in" "$R/out" "$R/err"
OUT=
event_start "photokit_$CMD"
shift
case "$CMD" in
  download|live)
    OUT=${1:?OUT_DIR is required}
    mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
    # Files land here first: the helper's permission covers Photos, not your other folders or disks.
    set -- "$R/files"; mkdir "$R/files"
    while IFS= read -r id || [ -n "$id" ]; do
      uuid=${id%%/*}; [ -n "$uuid" ] || continue
      have=
      for f in "$OUT/$uuid".* "$OUT/${uuid}_live.mov"; do
        case "$CMD:$f" in download:*.part|download:*_live.mov|live:"$OUT/$uuid".*) continue;; esac
        [ ! -e "$f" ] || have=$f
      done
      if [ -n "$have" ]; then printf '%s\n' "$have"; else printf '%s\n' "$id" >> "$R/in"; fi
    done
    [ -s "$R/in" ] || { event_end true "" '"n":0'; exit 0; } ;;
  import) [ $# -gt 1 ] || cat > "$R/in" ;;
  date|flags) cat > "$R/in" ;;
esac

open -g -n --env "PHOTOKIT_EXIT_FILE=$R/exit" --stdin "$R/in" --stdout "$R/out" --stderr "$R/err" "$APP" --args "$CMD" "$@" \
  || { echo "could not start the helper: is anyone logged in on this Mac's screen?" >&2; event_end false NoLoginSession; exit 1; }

shown=0; idle=0
move() {  # hand over finished files and new messages while the helper works
  if [ -n "$OUT" ]; then
    for f in "$R/files"/*; do
      case "$f" in *.part|"$R/files/*") continue;; esac
      mv -f "$f" "$OUT/" && printf '%s\n' "$OUT/$(basename "$f")"
    done
  fi
  size=$(stat -f %z "$R/err")
  if [ "$size" -gt "$shown" ]; then tail -c +$((shown + 1)) "$R/err" >&2; shown=$size; fi
}
until [ -e "$R/exit" ]; do
  sleep 0.3; move
  # 10 s without a live process (it never started, or it crashed) means nothing more is coming.
  if [ -e "$R/exit.pid" ] && kill -0 "$(cat "$R/exit.pid")" 2>/dev/null; then idle=0; else idle=$((idle + 1)); fi
  [ "$idle" -lt 33 ] || { echo "the helper stopped without finishing" >&2; event_end false HelperDied; exit 1; }
done
move
[ -n "$OUT" ] || cat "$R/out"
rc=$(cat "$R/exit")
n=$(grep -c . "$R/in" || true)
bad=$(grep -c -e '^FAILED' -e '^NOT FOUND' "$R/err" || true)
case "$rc" in 0) event_end true "" "\"n\":$n";; 3) event_end false NoPhotosPermission "\"n\":$n";; *) event_end false Failed "\"n\":$n,\"failed\":$bad";; esac
exit "$rc"
