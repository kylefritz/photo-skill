"""The captions (and titles) people typed on their photos, straight from the shared snapshot, so a
caption written a minute ago is there. (photo_text.py also finds captions, but Photos can take weeks to
add new ones to its search database.) Read-only, standard library only.

  captions.py [--library LIB] < uuids.txt      captions for these photos, oldest first
  captions.py [--library LIB] --search WORDS   photos whose caption or title has every word
      [--top 60]

Prints date, file name, uuid, caption, separated by tabs; then on stderr how many had one.
"""
import argparse
import sqlite3
import subprocess
import sys
from pathlib import Path

SQL = """select datetime(a.ZDATECREATED+978307200,'unixepoch','localtime'), coalesce(b.ZORIGINALFILENAME,''),
  a.ZUUID, coalesce(b.ZTITLE,''), coalesce(d.ZLONGDESCRIPTION,'')
  from ZASSET a join ZADDITIONALASSETATTRIBUTES b on b.ZASSET = a.Z_PK
  left join ZASSETDESCRIPTION d on d.ZASSETATTRIBUTES = b.Z_PK
  where a.ZTRASHEDSTATE = 0 and (length(trim(coalesce(b.ZTITLE,''))) > 0 or length(trim(coalesce(d.ZLONGDESCRIPTION,''))) > 0)"""


def one_line(s):
    return " / ".join(p.strip() for p in s.replace("\t", " ").splitlines() if p.strip())


def label(title, caption):
    title, caption = one_line(title), one_line(caption)
    return f"[title: {title}] {caption}".strip() if title and title != caption else caption


def captions(con, uuids=None, words=None):
    """[(date, file name, uuid, caption)], oldest first. Trashed photos are left out."""
    want = None if uuids is None else set(uuids)
    words = [w.casefold() for w in words or []]
    seen, out = set(), []
    for date, name, uuid, title, caption in con.execute(SQL):
        text = label(title, caption)
        if (want is not None and uuid not in want) or uuid in seen or not all(w in text.casefold() for w in words):
            continue
        seen.add(uuid)
        out.append((date or "", name, uuid, text))
    return sorted(out)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--library", default=str(Path.home() / "Pictures/Photos Library.photoslibrary"))
    p.add_argument("--search", nargs="+", metavar="WORD")
    p.add_argument("--top", type=int, default=0, help="print only the newest N")
    a = p.parse_args()
    uuids = None if a.search else [x.strip() for x in sys.stdin if x.strip()]
    r = subprocess.run(["sh", str(Path(__file__).with_name("snapshot.sh")), "", a.library], capture_output=True, text=True)
    if r.returncode:
        sys.exit(f"can't read the Photos library: {r.stderr.strip()}")
    con = sqlite3.connect(f"file:{r.stdout.strip()}?mode=ro", uri=True)
    found = captions(con, uuids, a.search and " ".join(a.search).split())
    for row in found[-a.top:] if a.top else found:
        print("\t".join(row))
    left = f" (newest {a.top} shown)" if a.top and len(found) > a.top else ""
    print(f"{len(found)} photos with a matching caption{left}" if a.search
          else f"{len(found)} of {len(set(uuids))} photos have a caption{left}", file=sys.stderr)


if __name__ == "__main__":
    main()
