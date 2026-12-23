#!/bin/sh
# Tests setup.sh --permissions against a made-up home folder. usage: sh test_setup.sh
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME="$T" PHOTO_SKILL_CACHE="$T/cache" SKILL_EVENTS_DIR=/none PHOTO_HELPER_ZIP=/none PHOTO_HELPER_APP="$T/Stand In.app"
C="$PHOTO_HELPER_APP/Contents"; mkdir -p "$C/MacOS" "$T/Pictures/Photos Library.photoslibrary/database"
cat > "$C/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.photo-skill.setup-test</string>
<key>CFBundleExecutable</key><string>photokit</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/></dict></plist>
P
cat > "$C/MacOS/photokit" <<'P'
#!/bin/sh
echo $$ > "$PHOTOKIT_EXIT_FILE.pid"
cat "$(dirname "$0")/../../../perm"
echo 0 > "$PHOTOKIT_EXIT_FILE"
P
chmod +x "$C/MacOS/photokit"
is() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1: got '$2', want '$3'"; cat "$T/o"; exit 1; }; }
run() { sh "$HERE/setup.sh" --permissions >"$T/o" 2>&1 && rc=0 || rc=$?; }
DB="$T/Pictures/Photos Library.photoslibrary/database/Photos.sqlite"

echo "not asked yet" > "$T/perm"; run
is "nothing granted: Full Disk Access is to do" "$rc $(grep -c '^TODO  Full Disk Access' "$T/o")" "1 1"
is "and Photos waits until it is needed" "$(grep -c '^later Photos' "$T/o")" 1
is "and it says what started this" "$(grep -c 'This session was started by' "$T/o")" 1
sqlite3 "$DB" "create table ZASSET(ZTRASHEDSTATE int); insert into ZASSET values(0)"
echo authorized > "$T/perm"; run
is "all granted" "$rc $(grep -c '^ok' "$T/o")" "0 2"
rm "$DB"; run
is "an old snapshot doesn't count as access" "$rc $(grep -c '^TODO  Full Disk Access' "$T/o")" "1 1"
echo denied > "$T/perm"; run
is "a refusal is told apart from never asked" "$(grep -c '^TODO  Photos.*turned off' "$T/o")" 1
