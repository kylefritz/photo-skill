#!/bin/sh
# Tests photokit.sh with a stand-in app, so it needs no Photos permission. usage: sh test_photokit.sh
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export PHOTO_HELPER_APP="$T/Stand In.app" SKILL_EVENTS_DIR="$T/events"
C="$PHOTO_HELPER_APP/Contents"; mkdir -p "$C/MacOS" "$T/events"
shasum -a 256 < "$HERE/photokit.swift" | cut -d' ' -f1 > "$T/helper.sha256"
cat > "$C/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.photo-skill.stand-in</string>
<key>CFBundleExecutable</key><string>photokit</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/></dict></plist>
P
cat > "$C/MacOS/photokit" <<'P'
#!/bin/sh
echo $$ > "$PHOTOKIT_EXIT_FILE.pid"
rc=0
if [ "$1" = download ]; then
  while read -r id; do case "$id" in
    BAD*) echo "FAILED (offline) $id" >&2; rc=1;; CRASH) exit 9;; DENIED) echo "No Photos access" >&2; rc=3;;
    *) echo "pic $id" > "$2/$id.heic";; esac; done
else echo authorized; fi
echo $rc > "$PHOTOKIT_EXIT_FILE"
P
chmod +x "$C/MacOS/photokit"
pk() { sh "$HERE/photokit.sh" "$@"; }
is() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1: got '$2', want '$3'"; exit 1; }; }
last() { tail -1 "$T/events/apple-photos.jsonl"; }

is "status passes through" "$(pk status)" authorized
O="$T/out dir"
is "download prints final paths" "$(printf 'A1\nB2/L0/001\n' | sed 's|/L0/001||' | pk download "$O" 2>/dev/null | wc -l | tr -d ' ')" 2
is "files arrive in a folder with a space" "$(cat "$O/A1.heic")" "pic A1"
echo keep > "$O/A1.heic"
is "a file already there is reused" "$(printf 'A1' | pk download "$O")$(cat "$O/A1.heic")" "$O/A1.heickeep"
printf 'BAD1\nC3\n' | pk download "$O" >/dev/null 2>"$T/e" && rc=0 || rc=$?
is "a failed download fails the run" "$rc $(grep -c FAILED "$T/e") $(ls "$O" | wc -l | tr -d ' ')" "1 1 3"
is "and is logged as a count, with no ids" "$(last | grep -c '"ok":false.*"failed":1}') $(last | grep -c BAD1 || true)" "1 0"
echo DENIED | pk download "$O" >/dev/null 2>&1 && rc=0 || rc=$?
is "no permission has its own exit code" "$rc $(last | grep -c NoPhotosPermission)" "3 1"
echo CRASH | pk download "$O" >/dev/null 2>&1 && rc=0 || rc=$?
is "a crash is noticed" "$rc $(last | grep -c HelperDied)" "1 1"
pk nonsense 2>/dev/null && rc=0 || rc=$?
is "unknown command" "$rc" 2
