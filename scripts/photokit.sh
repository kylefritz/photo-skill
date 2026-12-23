#!/bin/sh
# Run the PhotoKit helper (photokit.swift) from any shell. Builds it once.
#
#   sh photokit.sh status                         the Photos permission, without asking for it
#   sh photokit.sh doctor [UUID]                  check each step in turn; UUID also tests a real download
#   sh photokit.sh allow                          ask for it now; someone clicks Allow on the Mac's screen.
#                                                 Does nothing if it's already on
#   sh photokit.sh download OUT_DIR < uuids.txt   full-resolution originals, from iCloud if needed
#   sh photokit.sh live OUT_DIR < uuids.txt       motion half of Live Photos
#   sh photokit.sh import ALBUM [FILE...]         | date | flags     WRITE to the library
#   sh photokit.sh build [--ask-again]            rebuild after photokit.swift changes. Refuses if that would
#                                                 lose a working permission, unless told --ask-again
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
[ -n "$CMD" ] || { echo "usage: photokit.sh status | doctor [UUID] | allow | download OUT_DIR | live OUT_DIR | import ALBUM [FILE...] | date | flags | build" >&2; exit 2; }
case "$CMD" in status|doctor|allow|download|live|import|date|flags|build) ;; *) echo "unknown command: $CMD" >&2; exit 2;; esac
sum=$(shasum -a 256 < "$HERE/photokit.swift" | cut -d' ' -f1)

DIR=$(dirname "$APP")
P12=${PHOTO_HELPER_P12:-"$HOME/.appstoreconnect/private_keys/developer-id.p12"}

# What macOS ties the permission to. Ad hoc signing: this exact build, so any change loses it.
# A Developer ID: the certificate and bundle id, so it outlives rebuilds.
requirement() { codesign -d -r- "$1" 2>/dev/null | sed -n 's/^\(# \)*designated => //p'; }

# helper/ holds a copy signed with the author's Developer ID and notarized by Apple (package-helper.sh
# makes it), so nobody needs a compiler and updates keep the permission. Used only if it was built from
# this photokit.swift and its signature checks out. PHOTO_HELPER_COMPILE=1 compiles your own instead.
ZIP=${PHOTO_HELPER_ZIP:-"$HERE/../helper/photo-skill-helper.zip"}
signed_copy() {
  [ -z "${PHOTO_HELPER_COMPILE:-}${PHOTO_HELPER_SIGN:-}" ] && [ "$ID" = co.kylefritz.photo-skill-helper ] || return 1
  [ -f "$ZIP" ] && [ "$sum" = "$(cat "$(dirname "$ZIP")/source.sha256" 2>/dev/null)" ] || return 1
  mkdir "$1/zip" && ditto -x -k "$ZIP" "$1/zip" || return 1
  codesign --verify --strict -R="identifier \"$ID\" and anchor apple generic and certificate leaf[subject.OU] = \"75W4LUJ7MW\"" \
    "$1/zip/Photo Skill Helper.app" 2>/dev/null || { echo "note: the signed helper didn't pass its signature check; compiling instead" >&2; return 1; }
  mv "$1/zip/Photo Skill Helper.app" "$N"
}

build() {
  old=; [ ! -d "$APP" ] || old=$(requirement "$APP")
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/photokit-build.XXXXXX")
  trap 'rm -rf "$tmp"' EXIT
  N="$tmp/$(basename "$APP")"; C="$N/Contents"
  mkdir -p "$DIR"
  if signed_copy "$tmp"; then :; else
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
  if [ -s "$P12" ] && [ -s "$P12.pass" ] && command -v rcodesign >/dev/null; then
    rcodesign sign --p12-file "$P12" --p12-password-file "$P12.pass" "$N" >"$tmp/log" 2>&1 || { cat "$tmp/log" >&2; exit 1; }
  else
    codesign --force --sign "${PHOTO_HELPER_SIGN:--}" "$N" 2>/dev/null
  fi
  fi
  new=$(requirement "$N")
  if [ -d "$APP" ] && [ "$old" != "$new" ]; then
    if [ "${1:-}" != --ask-again ] && [ "$(sh "$0" status 2>/dev/null)" = authorized ]; then
      echo "not rebuilt: Photos access works now, and this build would lose it. The installed helper still works." >&2
      echo "To rebuild anyway, and have someone click Allow once more: photokit.sh build --ask-again" >&2
      exit 1
    fi
    # Clear the old build's answer so macOS asks instead of refusing. Not for a copy built somewhere
    # else under the real app's id: that would wipe the real app's permission.
    if [ -z "${PHOTO_HELPER_APP:-}" ] || [ -n "${PHOTO_HELPER_ID:-}" ]; then
      tccutil reset Photos "$ID" >/dev/null 2>&1 || true
    fi
  fi
  [ ! -d "$APP" ] || rm -rf "$APP"
  mv "$N" "$APP"
  printf '%s\n' "$sum" > "$DIR/helper.sha256"
  rm -rf "$tmp"
}

# Accounts with a desktop open. With fast user switching, a dialog shows only on its own account's.
desktops() { who | awk '$2 == "console" && !s[$1]++ { printf "%s%s", n++ ? " " : "", $1 }'; }

# One line per step, stopping at the first that fails, so a problem has a name.
doctor() {
  ok() { printf 'ok    %-11s %s\n' "$1" "$2"; }
  bad() { printf 'FAIL  %-11s %s\n' "$1" "$2"; exit "${3:-1}"; }
  [ -x "$APP/Contents/MacOS/photokit" ] && ok installed "$APP" || bad installed "run: photokit.sh build"
  req=$(requirement "$APP")
  case "$req" in
    *cdhash*) ok signature "ad hoc: works, but the next rebuild needs one more Allow click" ;;
    ?*) ok signature "certificate: rebuilds keep the permission" ;;
    *) ok signature "none readable" ;;
  esac
  [ "$sum" = "$(cat "$DIR/helper.sha256" 2>/dev/null)" ] && ok source "built from this photokit.swift" \
    || ok source "built from a different photokit.swift; still usable"
  who=$(desktops)
  case " $who " in *" $(id -un) "*) ;; *) bad screen "$(id -un) has no desktop session on this Mac; log in on its screen" ;; esac
  [ "$who" = "$(id -un)" ] && ok screen "$who is logged in" \
    || ok screen "several accounts are logged in ($who); a dialog shows only on $(id -un)'s desktop"
  perm=$(sh "$0" status 2>&1) || true
  case "$perm" in
    authorized) ok launch "the helper starts from this shell"; ok permission "on; nothing to click" ;;
    "not asked yet") ok launch "the helper starts from this shell"; bad permission "never answered. Run: photokit.sh allow" 3 ;;
    denied|limited|restricted) ok launch "the helper starts from this shell"
      bad permission "$perm. System Settings, Privacy & Security, Photos: Full Access for Photo Skill Helper" 3 ;;
    *) bad launch "$perm" ;;
  esac
  [ -n "${1:-}" ] || return 0
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/photokit-doctor.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
  printf '%s\n' "$1" | sh "$0" download "$tmp" >/dev/null 2>"$tmp/.err" && ok download "one original fetched" \
    || bad download "$(head -1 "$tmp/.err")"
}

if [ "$CMD" = doctor ]; then doctor "${2:-}"; exit 0; fi
if [ "$CMD" = allow ] && [ -x "$APP/Contents/MacOS/photokit" ] && [ "$(sh "$0" status 2>/dev/null)" = authorized ]; then
  echo "Photos access is already on. Nothing to click."
  exit 0
fi
if [ "$CMD" = allow ]; then
  case "$(desktops)" in *" "*) echo "Several accounts are logged in ($(desktops)). The dialog shows only on $(id -un)'s desktop." >&2 ;; esac
fi
if [ "$CMD" = build ] || [ ! -x "$APP/Contents/MacOS/photokit" ]; then
  build "${2:-}"
  [ "$CMD" != build ] || { echo "built $APP"; exit 0; }
elif [ "$sum" != "$(cat "$DIR/helper.sha256" 2>/dev/null)" ]; then
  echo "note: photokit.swift changed since the helper was built. The installed one still works; 'photokit.sh build' updates it" >&2
fi

R=$(mktemp -d "${TMPDIR:-/tmp}/photokit.XXXXXX")
trap 'rm -rf "$R"' EXIT
touch "$R/in" "$R/out" "$R/err"
OUT=
event_start "photokit_$CMD"
# Stopped (Ctrl-C, a timeout): say so in the log, and close the helper so no dialog is left behind.
stopped() {
  trap - INT TERM HUP
  [ ! -e "$R/exit.pid" ] || kill "$(cat "$R/exit.pid")" 2>/dev/null || true
  event_end false Interrupted; exit 130
}
trap stopped INT TERM HUP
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

shown=0; idle=0; launch=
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
  [ -n "$launch" ] || [ ! -e "$R/exit.pid" ] || launch=$(($(_ev_ms) - ${_ev_t0:-0}))
  # 10 s without a live process (it never started, or it crashed) means nothing more is coming.
  if [ -e "$R/exit.pid" ] && kill -0 "$(cat "$R/exit.pid")" 2>/dev/null; then idle=0; else idle=$((idle + 1)); fi
  [ "$idle" -lt 33 ] || { echo "the helper stopped without finishing" >&2; event_end false HelperDied "\"stage\":\"$([ -e "$R/exit.pid" ] && echo work || echo launch)\""; exit 1; }
done
move
[ -n "$OUT" ] || cat "$R/out"
rc=$(cat "$R/exit")
n=$(grep -c . "$R/in" || true)
bad=$(grep -c -e '^FAILED' -e '^NOT FOUND' "$R/err" || true)
case "$CMD" in status|allow) perm=$(head -1 "$R/out");; *) perm=authorized;; esac
[ "$rc" != 3 ] || perm=$(sed -n 's/^No Photos access (\([a-z ]*\)).*/\1/p' "$R/err" | head -1)
more="\"n\":$n${launch:+,\"launch_ms\":$launch},\"perm\":\"$perm\""
case "$rc:$perm" in
  0:authorized) event_end true "" "$more" ;;
  0:*|3:*) event_end false NoPhotosPermission "$more,\"stage\":\"permission\"" ;;
  *) event_end false Failed "$more,\"stage\":\"work\",\"failed\":$bad" ;;
esac
exit "$rc"
