"""Import files into Apple Photos (into an album) and log each file's Photos id. WRITES to the library.

usage: python3 -I import.py --album NAME --log LOG.jsonl [--dry-run] FILE [FILE ...]   (or file paths on stdin)

- Resumable: files already in LOG are skipped, so re-run after any stop.
- 50 files per AppleScript call. A big call once stopped partway and Photos then rejected every later
  call while its error dialog sat open, so the run stops at the first batch that comes back short.
- Photos gives out after ~2,500 imports per launch: it is quit and reopened every 1,500 files
  (a clean quit only works while no dialog is open).
- No two files with the same name share a batch: Photos returns filenames, and they're matched back by name.
LOG lines: {"ts", "file" (absolute path), "photos_id" (PhotoKit localIdentifier), "album"}.
"""
import json
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

BATCH = 50
RESTART_EVERY = 1500

APPLESCRIPT = """
on run argv
  set albumName to item 1 of argv
  set fileList to {}
  repeat with p in (rest of argv)
    set end of fileList to (POSIX file (p as text)) as alias
  end repeat
  tell application "Photos"
    if not (exists album albumName) then make new album named albumName
    with timeout of 7200 seconds
      set imported to import fileList into album albumName skip check duplicates true
    end timeout
    set out to ""
    repeat with m in imported
      set out to out & (id of m) & tab & (filename of m) & linefeed
    end repeat
    return out
  end tell
end run
"""


def opt(args, name):
    i = args.index(name)
    val = args[i + 1]
    del args[i:i + 2]
    return val


def batches(files):
    cur, names = [], set()
    for f in files:
        if len(cur) == BATCH or f.name in names:
            yield cur
            cur, names = [], set()
        cur.append(f)
        names.add(f.name)
    if cur:
        yield cur


def restart_photos():
    print("  restarting Photos", flush=True)
    q = subprocess.run(["osascript", "-e", 'tell application "Photos" to quit'], capture_output=True, text=True)
    if q.returncode != 0:
        sys.exit(f"Photos would not quit ({q.stderr.strip()}); a dialog is probably open.")
    for _ in range(60):
        if subprocess.run(["pgrep", "-x", "Photos"], capture_output=True).returncode != 0:
            break
        time.sleep(1)
    else:
        sys.exit("Photos still running 60s after quit")
    subprocess.run(["open", "-a", "Photos"], check=True)
    time.sleep(15)


def import_batch(batch, album, log):
    res = subprocess.run(["osascript", "-e", APPLESCRIPT, album, *map(str, batch)], capture_output=True, text=True)
    if res.returncode != 0:
        sys.exit(f"osascript failed: {res.stderr.strip()}")
    by_name = {f.name: f for f in batch}
    ts = datetime.now(timezone.utc).isoformat()
    n = 0
    with log.open("a") as out:
        for line in res.stdout.splitlines():
            if not line.strip():
                continue
            pid, fname = line.split("\t", 1)
            f = by_name.pop(fname, None)
            if f is None:
                print(f"  returned but unmatched: {fname}")
                continue
            out.write(json.dumps({"ts": ts, "file": str(f), "photos_id": pid, "album": album}) + "\n")
            n += 1
    return n, sorted(map(str, by_name.values()))


def main():
    args = sys.argv[1:]
    dry = "--dry-run" in args
    if dry:
        args.remove("--dry-run")
    album, log = opt(args, "--album"), Path(opt(args, "--log"))
    paths = args or [l.strip() for l in sys.stdin if l.strip()]
    files = [Path(p).resolve() for p in paths]
    absent = [str(f) for f in files if not f.is_file()]
    if absent:
        sys.exit(f"{len(absent)} files not found, e.g. {absent[0]}")
    done = set()
    if log.exists():
        done = {json.loads(l)["file"] for l in log.read_text().splitlines() if l.strip()}
    todo = [f for f in files if str(f) not in done]
    print(f"{len(todo)} to import into album {album!r}, {len(files) - len(todo)} already in {log}")
    if dry or not todo:
        return

    total, since_restart = 0, 0
    for i, batch in enumerate(batches(todo), 1):
        if since_restart + len(batch) > RESTART_EVERY:
            restart_photos()
            since_restart = 0
        n, missing = import_batch(batch, album, log)
        total += n
        since_restart += len(batch)
        print(f"  batch {i}: {n}/{len(batch)}", flush=True)
        if missing:
            print(f"STOPPED: Photos did not return {len(missing)} files; check Photos for an error dialog.",
                  *missing[:10], sep="\n  ")
            sys.exit(2)
        time.sleep(2)
    print(f"imported {total}")


if __name__ == "__main__":
    main()
