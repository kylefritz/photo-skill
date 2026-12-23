#!/bin/sh
# Tests photokit.sh with a stand-in app, so it needs no Photos permission. usage: sh test_photokit.sh
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export PHOTO_HELPER_ZIP=/none PHOTO_HELPER_APP="$T/Stand In.app" SKILL_EVENTS_DIR="$T/events"
C="$PHOTO_HELPER_APP/Contents"; mkdir -p "$C/MacOS" "$T/events"
shasum -a 256 < "$HERE/photokit.swift" | cut -d' ' -f1 > "$T/helper.sha256"
cat > "$C/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.photo-skill.stand-in</string>
<key>CFBundleExecutable</key><string>photokit</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/></dict></plist>
P
cat > "$C/MacOS/photokit" <<'P'
#!/bin/sh
PHOTO_TEST=$(cd "$(dirname "$0")/../../.." && pwd)
echo $$ > "$PHOTOKIT_EXIT_FILE.pid"
rc=0
if [ "$1" = download ]; then
  while read -r id; do case "$id" in
    BAD*) echo "FAILED (offline) $id" >&2; rc=1;; CRASH) exit 9;; DENIED) echo "No Photos access" >&2; rc=3;;
    *) echo "pic $id" > "$2/$id.heic";; esac; done
elif [ "$1" = allow ] && [ -e "$PHOTO_TEST/hang" ]; then sleep 60
else [ ! -e "$PHOTO_TEST/perm" ] && echo authorized || cat "$PHOTO_TEST/perm"; [ "$1" != allow ] || touch "$PHOTO_TEST/dialog"; fi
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
is "and is logged as a count, with no ids" "$(last | grep -c '"ok":false.*"stage":"work","failed":1}') $(last | grep -c BAD1 || true)" "1 0"
echo DENIED | pk download "$O" >/dev/null 2>&1 && rc=0 || rc=$?
is "no permission has its own exit code" "$rc $(last | grep -c NoPhotosPermission)" "3 1"
echo CRASH | pk download "$O" >/dev/null 2>&1 && rc=0 || rc=$?
is "a crash is noticed" "$rc $(last | grep -c 'HelperDied.*"stage":"work"')" "1 1"
pk nonsense 2>/dev/null && rc=0 || rc=$?
is "unknown command" "$rc" 2

is "status logs the permission" "$(pk status) $(last | grep -c '"perm":"authorized"')" "authorized 1"
is "the log says who ran it" "$(CLAUDECODE=1 pk status >/dev/null; last | grep -c '"by":"agent"') $(CLAUDECODE= pk status >/dev/null; last | grep -c '"by":"person"')" "1 1"
pk allow >"$T/o" 2>&1
is "allow when it's already on asks nothing" "$(grep -c 'already on' "$T/o") $(ls "$T/dialog" 2>/dev/null | wc -l | tr -d ' ')" "1 0"
echo "not asked yet" > "$T/perm"
pk status >/dev/null
is "a missing permission is not logged as fine" "$(last | grep -c '"ok":false.*NoPhotosPermission.*"perm":"not asked yet"')" 1
touch "$T/hang"
sh "$HERE/photokit.sh" allow >/dev/null 2>&1 & w=$!
n=0; until pgrep -f "$T/Stand In.app.* allow" >/dev/null || [ $n -gt 50 ]; do sleep 0.2; n=$((n+1)); done
kill -TERM $w; wait $w 2>/dev/null || true; sleep 0.5
is "a stopped run is logged and takes its helper with it" "$(last | grep -c Interrupted) $(pgrep -f "$T/Stand In.app.* allow" | wc -l | tr -d ' ')" "1 0"
rm "$T/hang"
pk doctor >"$T/o" 2>&1 && rc=0 || rc=$?
is "doctor names the segment that fails" "$rc $(grep -c '^FAIL  permission' "$T/o")" "3 1"
rm "$T/perm"
pk doctor >"$T/o" 2>&1 && rc=0 || rc=$?
is "doctor passes when all is well" "$rc $(grep -c '^FAIL' "$T/o" || true)" "0 0"

# build: a stand-in compiler and tccutil, so nothing here can touch the real permission
B="$T/bin"; mkdir "$B"
printf '#!/bin/sh\nwhile [ "$1" != -o ]; do shift; done\ncp "%s" "$2"\n' "$C/MacOS/photokit" > "$B/swiftc"
printf '#!/bin/sh\necho "$@" >> "%s"\n' "$T/tcc" > "$B/tccutil"
chmod +x "$B/swiftc" "$B/tccutil"
bk() { PATH="$B:$PATH" PHOTO_HELPER_P12=/none pk build "$@"; }
bk >"$T/o" 2>&1 && rc=0 || rc=$?
is "build refuses to throw away a working permission" "$rc $(grep -c 'ask-again' "$T/o") $(ls "$T/tcc" 2>/dev/null | wc -l | tr -d ' ')" "1 1 0"
bk --ask-again >"$T/o" 2>&1 && rc=0 || rc=$?
is "a test copy never clears the real app's permission" "$rc $(ls "$T/tcc" 2>/dev/null | wc -l | tr -d ' ')" "0 0"
export PHOTO_HELPER_ID=local.photo-skill.stand-in
bk --ask-again >"$T/o" 2>&1
is "a chosen rebuild clears the old answer" "$(wc -l < "$T/tcc" | tr -d ' ')" 1
rm "$T/tcc"
bk >"$T/o" 2>&1 && rc=0 || rc=$?
is "an identical rebuild keeps the permission" "$rc $(ls "$T/tcc" 2>/dev/null | wc -l | tr -d ' ')" "0 0"

# The signed copy in helper/. Installed into a scratch folder and never launched.
unset PHOTO_HELPER_ID
Z=$(cd "$HERE/.." && pwd)/helper/photo-skill-helper.zip
printf '#!/bin/sh\necho compiled >> "%s"\nexit 1\n' "$T/compiled" > "$B/swiftc"
zk() { PATH="$B:$PATH" PHOTO_HELPER_ZIP="$1" PHOTO_HELPER_APP="$T/signed/Helper.app" sh "$HERE/photokit.sh" build; }
is "the signed copy matches photokit.swift" "$(cat "$HERE/../helper/source.sha256")" "$(shasum -a 256 < "$HERE/photokit.swift" | cut -d' ' -f1)"
zk "$Z" >"$T/o" 2>&1 && rc=0 || rc=$?
is "the signed copy installs without a compiler" "$rc $(ls "$T/compiled" 2>/dev/null | wc -l | tr -d ' ') $(codesign -d -r- "$T/signed/Helper.app" 2>&1 | grep -c 75W4LUJ7MW)" "0 0 1"
mkdir "$T/bad"; ditto -x -k "$Z" "$T/bad"; echo x >> "$T/bad/Photo Skill Helper.app/Contents/Info.plist"
ditto -c -k --keepParent "$T/bad/Photo Skill Helper.app" "$T/bad.zip"; cp "$HERE/../helper/source.sha256" "$T/source.sha256"
trash "$T/signed" 2>/dev/null || rm -rf "$T/signed"
zk "$T/bad.zip" >"$T/o" 2>&1 && rc=0 || rc=$?
is "an altered copy is not installed" "$rc $(ls -d "$T/signed/Helper.app" 2>/dev/null | wc -l | tr -d ' ') $(wc -l < "$T/compiled" | tr -d ' ')" "1 0 1"
