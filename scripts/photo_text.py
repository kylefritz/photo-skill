"""Instant search over what Photos already knows in words: text in the picture, Apple's labels, places
and venues, events, people, albums, titles, captions and file names. osxphotos and the MCP take 30-50 s
to answer the same questions because they load the whole library; this copies the words out of Photos'
own search database once a night into a small full-text index. Standard library only.

  photo_text.py build                             rebuild the index (read-only on Photos)
  photo_text.py search "receipt brooklyn"         best matches first
      [--in text|labels|place|people|albums|title] look in one field
      [--from 2024-01-01] [--to 2024-12-31]        dates, both inclusive
      [--mine] [--photos | --videos] [--top 60]    --mine leaves out shared albums and Messages
      [--ids]                                      bare ids, to pipe to uuid_sheets.sh or --within
  photo_text.py status

Words are all required, word endings are ignored, and "quoted phrases", OR and NOT work (not phrases of
text in a picture: Photos keeps those words but not their order). Photos adds words when the Mac is idle,
so the newest photos can lack them for days or weeks; a note says how many. Results are checked against the current snapshot, so deleted photos never show. The index holds private text: it lives in ~/Library/Application Support/photo-skill, never in a repo. Env: PHOTO_TEXT_DB, PHOTOS_LIBRARY.
"""
import argparse, json, os, sqlite3, struct, subprocess, sys, tempfile, time
from datetime import datetime, timezone
from pathlib import Path
from uuid import UUID

HOME = Path.home()
DB = Path(os.environ.get("PHOTO_TEXT_DB") or HOME / "Library/Application Support/photo-skill/text.sqlite")
LIB = Path(os.environ.get("PHOTOS_LIBRARY") or HOME / "Pictures/Photos Library.photoslibrary")
FIELDS = ["text", "labels", "place", "people", "albums", "title"]


def log(op, start, ok=True, **more):
    """One local line per run, only if the log folder exists (see event.sh)."""
    folder = Path(os.environ.get("SKILL_EVENTS_DIR") or HOME / ".local/state/skill-events")
    if folder.is_dir():
        row = {"at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "skill": "apple-photos", "op": op,
               "ok": ok, "ms": int((time.time() - start) * 1000), **more}
        try:
            with open(folder / "apple-photos.jsonl", "a") as f:
                f.write(json.dumps(row) + "\n")
        except OSError:
            pass


def field(category):
    """Photos' search category number -> our field. The numbers are for Photos 8 and later."""
    c = category
    if c == 1203:
        return "text"
    if c < 1100 or c in (1520, 1700, 1701):  # addresses up to country, kinds of place, landmarks, venues
        return "place"
    if 1300 <= c < 1400:
        return "people"
    if 1400 <= c < 1500:
        return "albums"
    if c in (1200, 1201, 1202, 2100, 2200, 2300):  # keywords, titles, captions, file names, app, camera
        return "title"
    return None if c in (1205, 2400, 2401, 2700) else "labels"  # scenes, events, seasons, media kinds, documents...


def words(library):
    """uuid -> one string per field, from a throwaway clone of Photos' search database."""
    src = Path(library) / "database/search/psi.sqlite"
    cache = Path(os.environ.get("PHOTO_SKILL_CACHE") or HOME / "Library/Caches/photo-skill")
    cache.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cache, prefix="words-") as tmp:
        for f in (src, Path(f"{src}-wal")):
            if f.exists():
                subprocess.run(["cp", "-c", str(f), tmp], check=True)
        # Pull it into memory in one sequential read: on a busy disk, the scattered reads below take minutes.
        with open(Path(tmp) / "psi.sqlite", "rb") as f:
            while f.read(1 << 24):
                pass
        con = sqlite3.connect(Path(tmp) / "psi.sqlite")
        con.execute("pragma mmap_size=4000000000")
        con.text_factory = lambda b: b.decode("utf-8", "replace")
        con.execute("pragma synchronous=off")
        name = {g: (f, w.strip("\0 ")) for g, c, w in con.execute("select rowid, category, content_string from groups") if w and (f := field(c))}
        # The id is stored as two little-endian integers.
        uuid = {r: str(UUID(bytes=struct.pack("<qq", a, b))).upper() for r, a, b in con.execute("select rowid, uuid_0, uuid_1 from assets")}
        found = {}
        for asset, group in con.execute("select assetid, groupid from ga"):
            if group in name and asset in uuid:
                f, w = name[group]
                found.setdefault(uuid[asset], {}).setdefault(f, []).append(w)
        con.close()
    return {u: {f: " ; ".join(dict.fromkeys(ws)) for f, ws in by.items()} for u, by in found.items()}


def rows(library, snap):
    found = words(library)
    for uuid, date, kind, saved, hidden in sqlite3.connect(f"file:{snap}?mode=ro", uri=True).execute(
            """select ZUUID, strftime('%Y-%m-%d %H:%M', ZDATECREATED+978307200, 'unixepoch', 'localtime'), ZKIND,
               ZSAVEDASSETTYPE, ZHIDDEN from ZASSET where ZTRASHEDSTATE = 0"""):
        w = found.get(uuid)
        if w:
            yield (uuid, date or "", int(kind == 1), int(saved not in (3, 6)), int(bool(hidden)), *(w.get(f, "") for f in FIELDS))


def write(items, path):
    """Builds beside the old index, then swaps it in, so a search never sees a half-built one."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".building")
    tmp.unlink(missing_ok=True)
    con = sqlite3.connect(tmp)
    os.chmod(tmp, 0o600)
    con.executescript(f"""pragma journal_mode=off; pragma synchronous=off;
      create table photo(id integer primary key, uuid text unique, date text, video int, shared int, hidden int);
      create virtual table words using fts5({', '.join(FIELDS)}, tokenize='porter unicode61 remove_diacritics 2');""")
    n = 0
    for n, r in enumerate(items, 1):
        con.execute("insert into photo values(?,?,?,?,?,?)", (n, *r[:5]))
        con.execute(f"insert into words(rowid, {', '.join(FIELDS)}) values({','.join('?' * 7)})", (n, *r[5:]))
    con.execute("insert into words(words) values('optimize')")
    con.commit()
    con.close()
    if not n:
        tmp.unlink()
        sys.exit("no photos read; keeping the old index")
    os.replace(tmp, path)
    return n


def build(_):
    t = time.time()
    snap = snapshot()
    if not snap:
        sys.exit("can't read the Photos library (Full Disk Access?)")
    try:
        n = write(rows(LIB, snap), DB)
    except (OSError, subprocess.CalledProcessError, sqlite3.Error) as e:
        log("text_build", t, ok=False, error=type(e).__name__)
        raise
    log("text_build", t, n=n)
    print(f"indexed {n} photos and videos in {time.time() - t:.0f} s ({DB.stat().st_size / 1e6:.0f} MB)")


def snapshot():
    r = subprocess.run(["sh", str(Path(__file__).with_name("snapshot.sh")), "", str(LIB)], capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else None


def find(con, query, a):
    where, args = ["words match ?"], [f"{{{a.field}}} : ({query})" if a.field else query]
    for flag, sql, val in ((a.since, "date >= ?", a.since), (a.until, "date <= ?", f"{a.until} 23:59")):
        if flag:
            where.append(sql)
            args.append(val)
    for flag, sql in ((a.mine, "shared = 0"), (a.photos, "video = 0"), (a.videos, "video = 1")):
        if flag:
            where.append(sql)
    if a.alive:
        con.execute("attach ? as live", (f"file:{a.alive}?mode=ro",))
        where.append("exists(select 1 from live.ZASSET z where z.ZUUID = uuid and z.ZTRASHEDSTATE = 0)")
    try:
        return con.execute(f"""select uuid, date, hidden, snippet(words, -1, '[', ']', '…', 10) from words
            join photo on photo.id = words.rowid where {' and '.join(where)} order by rank limit ?""", (*args, a.top)).fetchall()
    except sqlite3.OperationalError as e:
        if "fts5" not in str(e) and "no such column" not in str(e):
            raise
        return None


def search(a):
    t = time.time()
    if not DB.exists():
        sys.exit("no text index yet: run photo_text.py build")
    con = sqlite3.connect(f"file:{DB}?mode=ro", uri=True)
    a.alive = snapshot()
    hits = find(con, a.query, a)
    if hits is None:  # punctuation such as 7-eleven or o'brien isn't query syntax: search the plain words
        con = sqlite3.connect(f"file:{DB}?mode=ro", uri=True)
        hits = find(con, " ".join('"' + w.replace('"', "") + '"' for w in a.query.split()), a) or []
    for uuid, date, hidden, words in hits:
        print(uuid if a.ids else f"{uuid}\t{date}\t{'HIDDEN ' if hidden else ''}{' '.join(words.split())}")
    if a.alive:
        newest = con.execute("select max(date) from photo where shared = 0").fetchone()[0]
        late = sqlite3.connect(f"file:{a.alive}?mode=ro", uri=True).execute(
            """select count(*) from ZASSET where ZTRASHEDSTATE = 0 and ZSAVEDASSETTYPE in (3, 6)
               and strftime('%Y-%m-%d %H:%M', ZDATECREATED+978307200, 'unixepoch', 'localtime') > ?""", (newest,)).fetchone()[0]
        if late:
            print(f"note: {late} photos after {newest} have no words yet; find those by date or with photo_index", file=sys.stderr)
    log("text_search", t, hits=len(hits))


def status(_):
    if not DB.exists():
        sys.exit("no text index yet: run photo_text.py build")
    n = sqlite3.connect(f"file:{DB}?mode=ro", uri=True).execute("select count(*) from photo").fetchone()[0]
    print(f"{n} photos and videos, built {datetime.fromtimestamp(DB.stat().st_mtime):%Y-%m-%d %H:%M}, {DB}")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(required=True)
    sub.add_parser("build").set_defaults(run=build)
    sub.add_parser("status").set_defaults(run=status)
    s = sub.add_parser("search")
    s.add_argument("query")
    s.add_argument("--in", dest="field", choices=FIELDS)
    s.add_argument("--from", dest="since")
    s.add_argument("--to", dest="until")
    s.add_argument("--top", type=int, default=60)
    for f in ("mine", "photos", "videos", "ids"):
        s.add_argument("--" + f, action="store_true")
    s.set_defaults(run=search)
    a = p.parse_args()
    a.run(a)


if __name__ == "__main__":
    main()
