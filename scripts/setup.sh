#!/bin/sh
# Check (and where it's safe, install) what photo-skill needs on this Mac.
# Re-runnable: it changes nothing that is already in place.
#
# usage: sh scripts/setup.sh [--mcp] [--index] [--permissions]
#   --permissions  only report what macOS allows right now; shows no dialog and installs nothing but the helper
#   --mcp    also install the optional apple-photos MCP server (pinned, hash-checked) and
#            register it with Claude Code. Without it the skill still works: SQL + osxphotos CLI.
#   --index  also install the nightly photo search index job (photo_index.sh install-nightly).
#            The first build itself is separate: photo_index.sh build (about an hour per 100k photos).
#
# What it can't do for you: macOS permissions, which only a person can grant (it says how).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
LIB="$HOME/Pictures/Photos Library.photoslibrary"
MCP_VERSION=2.2.5
MCP_INDEX_SHA=3b4a3f912c3db8f376f21a687e30a4924728c80a88f611b0ce124479bd11aa92
MCP_REQS_SHA=649201f1c949ae7c9cc1bf6ac9311ff43dc17c9463f5ff21f49c998184fe7ed9
want_mcp=; want_index=; only_perm=
for a in "$@"; do
  case "$a" in --mcp) want_mcp=1 ;; --index) want_index=1 ;; --permissions) only_perm=1 ;; *) echo "unknown option $a" >&2; exit 2 ;; esac
done
problems=0
ok()   { echo "ok    $*"; }
todo() { echo "TODO  $*"; problems=$((problems + 1)); }

# The app or program at the top of this process's family: the one macOS holds responsible, as a rule.
started_by() {
  p=$$; top=; app=
  while [ "${p:-0}" -gt 1 ]; do
    c=$(ps -o comm= -p "$p"); top=$c
    case "$c" in *.app/*) app=$(basename "${c%%.app/*}") ;; *sshd*) app=ssh ;; esac
    p=$(ps -o ppid= -p "$p" | tr -d ' ')
  done
  case "$app" in
    ssh) echo "ssh (its switch is System Settings > General > Sharing > Remote Login > (i) > Allow full disk access for remote users)" ;;
    ?*) echo "$app" ;;
    *) echo "$top, which is not an app: a background service or a terminal multiplexer. Start Claude from a normal terminal window, or add that program with the + button" ;;
  esac
}

# What macOS allows right now. Asks for nothing and shows no dialog.
permissions() {
  if err=$(sh "$HERE/snapshot.sh" "" "$LIB" 2>&1 >/dev/null) && [ -z "$err" ]; then
    ok "Full Disk Access: the library can be read"
  else
    todo "Full Disk Access, needed for everything: System Settings > Privacy & Security > Full Disk Access. This session was started by $(started_by). Turn that on, then quit and reopen it"
  fi
  perm=$(sh "$HERE/photokit.sh" status 2>/dev/null) || true
  case "$perm" in
    authorized) ok "Photos (Photo Skill Helper): full-size originals, import, hide, favorite" ;;
    "not asked yet") echo "later Photos (Photo Skill Helper): only for full-size originals, import, hide and favorite. When first needed: photokit.sh allow" ;;
    denied|limited|restricted) todo "Photos is turned off or limited ($perm): System Settings > Privacy & Security > Photos > Photo Skill Helper > Full Access" ;;
    *) todo "Photos: the helper didn't start; run photokit.sh doctor" ;;
  esac
}

[ "$(uname)" = Darwin ] || { echo "photo-skill only works on macOS"; exit 1; }

if [ -n "$only_perm" ]; then permissions; exit "$problems"; fi

# uv runs osxphotos and the contact-sheet script; mise installs it when it's missing.
if command -v uv >/dev/null 2>&1; then
  ok "uv $(uv --version | cut -d' ' -f2)"
elif command -v mise >/dev/null 2>&1 && mise use -g uv@latest >/dev/null 2>&1; then
  ok "uv installed with mise (mise use -g uv@latest)"
else
  todo "uv is missing: install mise (https://mise.jdx.dev) then run: mise use -g uv@latest"
fi

command -v sqlite3 >/dev/null 2>&1 && ok "sqlite3" || todo "sqlite3 is missing (it ships with macOS)"

if xcode-select -p >/dev/null 2>&1 && command -v swiftc >/dev/null 2>&1; then
  ok "Command Line Tools"
else
  echo "skip  Command Line Tools (only for the nightly index job, or to compile the Photos helper yourself: xcode-select --install)"
fi

command -v exiftool >/dev/null 2>&1 && ok "exiftool" \
  || echo "skip  exiftool (only for fixing dates before an import: brew install exiftool)"

if [ -d "$LIB" ]; then
  ok "Photos library at $LIB"
else
  todo "no library at $LIB; pass the right path to snapshot.sh and --library"
fi

permissions
python3 -I "$HERE/photo_text.py" status >/dev/null 2>&1 && ok "word search index" \
  || echo "skip  word search index not built (a few minutes, once: python3 -I photo_text.py build)"

# Warm uv's cache so the first real query doesn't spend a minute downloading.
if command -v uv >/dev/null 2>&1; then
  if uvx --from osxphotos osxphotos version >/dev/null 2>&1; then ok "osxphotos (via uvx)"; else todo "uvx could not run osxphotos"; fi
  if uv run --no-project --with pillow python -c "import PIL" >/dev/null 2>&1; then ok "pillow (via uv)"; else todo "uv could not fetch pillow"; fi
fi

P="$HOME/.bun/install/global/node_modules/apple-photos-mcp"
if [ -n "$want_mcp" ]; then
  # bun and node from PATH, or through mise when they aren't installed globally
  if command -v bun >/dev/null 2>&1; then bun="bun"; elif command -v mise >/dev/null 2>&1; then bun="mise exec bun@latest -- bun"; else bun=; fi
  if command -v node >/dev/null 2>&1; then node=$(command -v node)
  elif command -v mise >/dev/null 2>&1; then node=$(mise exec node@lts -- sh -c 'command -v node'); else node=; fi
  if [ -z "$bun" ] || [ -z "$node" ]; then
    todo "the MCP needs bun and node (install them, or mise: https://mise.jdx.dev)"
  else
    [ -d "$P" ] || $bun add -g "apple-photos-mcp@$MCP_VERSION" >/dev/null
    got_index=$(shasum -a 256 "$P/build/index.js" 2>/dev/null | cut -d' ' -f1)
    got_reqs=$(shasum -a 256 "$P/requirements.txt" 2>/dev/null | cut -d' ' -f1)
    if [ "$got_index" != "$MCP_INDEX_SHA" ] || [ "$got_reqs" != "$MCP_REQS_SHA" ]; then
      todo "apple-photos-mcp at $P is not the reviewed $MCP_VERSION build; not registering it"
    else
      [ -f "$P/venv/.deps-ok" ] || {
        uv venv "$P/venv" --python 3.13 --seed >/dev/null &&
        uv pip install --python "$P/venv/bin/python3" -r "$P/requirements.txt" >/dev/null &&
        cp "$P/requirements.txt" "$P/venv/.deps-ok"
      }
      if command -v claude >/dev/null 2>&1; then
        claude mcp get apple-photos >/dev/null 2>&1 || claude mcp add apple-photos --scope user \
          -e APPLE_PHOTOS_MCP_TIMEOUT=300000 -e APPLE_PHOTOS_MCP_NO_AUTO_SETUP=1 -- "$node" "$P/build/index.js"
        ok "apple-photos MCP registered; restart Claude to load it"
      else
        todo "no claude CLI; add an MCP server named apple-photos: command $node, arg $P/build/index.js, env APPLE_PHOTOS_MCP_TIMEOUT=300000 and APPLE_PHOTOS_MCP_NO_AUTO_SETUP=1"
      fi
    fi
  fi
elif [ -d "$P" ]; then
  ok "apple-photos MCP installed"
else
  echo "skip  apple-photos MCP (optional; adds place, label and text-in-photo search: setup.sh --mcp)"
fi

if [ -n "$want_index" ]; then
  sh "$HERE/photo_index.sh" install-nightly || todo "photo_index.sh install-nightly failed (above)"
fi
idx=$(sh "$HERE/photo_index.sh" status 2>/dev/null | head -2 | tr '\n' ';')
case "$idx" in
  *"(0 photos)"*) echo "skip  photo search index not built (optional: photo_index.sh build, then setup.sh --index)" ;;
  *) ok "photo search index: $idx" ;;
esac

[ "$problems" -eq 0 ] && echo "ready" || echo "$problems thing(s) to fix above"
exit "$problems"
