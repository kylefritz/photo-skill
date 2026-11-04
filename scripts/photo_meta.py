"""Dump what Apple Photos already knows about each item to JSONL, so it can be grepped: free signals
from the analysis Photos runs on-device (scene labels, text in the photo, an AI caption, place names,
people you've named, an aesthetic score). No model runs here. Read-only.

usage: uv run --no-project --with osxphotos python -I photo_meta.py OUT.jsonl [--uuids IDS.txt]
  Default OUT: $PHOTO_INDEX_DIR/meta.jsonl. Loading the library takes ~30 s, then a few ms per item.

One line per item: {"uuid", "date", "video", "favorite", "hidden", "shared", "place", "city",
"labels", "caption", "text", "people", "score"}. Then, for example:
  rg -i 'torii|shrine' meta.jsonl | jq -r .uuid > hits.txt
  jq -r 'select(.text | test("receipt|total"; "i")) | .uuid' meta.jsonl
and pass hits.txt to index_search.py --within, or union it with an embedding search.
Empty fields mean Photos hasn't analyzed that item (new imports, shared items) or found nothing.
"""
import json
import os
import sys
from pathlib import Path

import osxphotos

LIB = Path(os.environ.get("PHOTOS_LIBRARY") or Path.home() / "Pictures/Photos Library.photoslibrary")
STORE = Path(os.environ.get("PHOTO_INDEX_DIR") or Path.home() / "Library/Application Support/photo-skill/index")


def safe(fn, default=None):
    try:
        return fn()
    except Exception:
        return default


def main():
    args = sys.argv[1:]
    want = None
    if "--uuids" in args:
        i = args.index("--uuids")
        want = [l.strip() for l in Path(args[i + 1]).read_text().splitlines() if l.strip()]
        del args[i:i + 2]
    out = Path(args[0]) if args else STORE / "meta.jsonl"
    out.parent.mkdir(parents=True, exist_ok=True)
    db = osxphotos.PhotosDB(dbfile=str(LIB))  # always the explicit path: see SKILL.md on hanging
    photos = [p for p in (db.get_photo(u) for u in want) if p] if want else db.photos(intrash=False)
    n = 0
    with out.open("w") as f:
        for p in photos:
            si = safe(lambda: p.search_info)
            row = {
                "uuid": p.uuid,
                "date": p.date.isoformat(timespec="seconds") if p.date else None,
                "video": p.ismovie, "favorite": p.favorite, "hidden": p.hidden, "shared": p.shared,
                "place": safe(lambda: p.place.name if p.place else None),
                "city": safe(lambda: si.city) if si else None,
                "labels": safe(lambda: p.labels, []),
                "caption": safe(lambda: p.ai_caption),
                "text": (safe(lambda: si.detected_text) or None) if si else None,
                "people": [x for x in safe(lambda: p.persons, []) if x and x != "_UNKNOWN_"],
                "score": safe(lambda: round(p.score.overall, 3)),
            }
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
            n += 1
    print(f"wrote {n} items to {out}", file=sys.stderr)


if __name__ == "__main__":
    main()
