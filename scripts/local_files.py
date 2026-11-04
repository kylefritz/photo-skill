"""Map Photos asset UUIDs to the best file already on this Mac. Read-only; never triggers an iCloud download.

usage: python3 -I local_files.py [LIBRARY] < uuids.txt > paths.txt
  Prints one path per UUID: the original if it's on disk, else the largest local derivative
  (iCloud-optimized libraries keep only previews for many photos). Looks in the main library and in
  every scopes/* folder: cloudsharing (shared albums, ZSAVEDASSETTYPE 4) and syndication (Shared with
  You from Messages, 12). UUIDs with nothing local go to stderr as "MISSING <uuid>".
  Pipe the output to sheets.py with INPUT "-", or use uuid_sheets.sh for both steps.
"""
import sys
from pathlib import Path

VIDEO = (".mov", ".mp4", ".m4v")
lib = Path(sys.argv[1] if len(sys.argv) > 1 else Path.home() / "Pictures/Photos Library.photoslibrary")
roots = [lib, *sorted(p for p in (lib / "scopes").glob("*") if p.is_dir())]


def original(uuid):
    found = [p for root in roots for p in (*(root / "originals" / uuid[0]).glob(f"{uuid}.*"),
                                           *(root / "data").glob(f"*/*/{uuid}.*"))]
    stills = [p for p in found if p.suffix.lower() not in VIDEO]
    return (stills or found or [None])[0]


def derivative(uuid):
    derivs = [p for root in roots for sub in ("derivatives", "derivatives/masters")
              for p in (root / "resources" / sub / uuid[0]).glob(f"{uuid}_*")
              if p.suffix.lower() in (".jpeg", ".jpg", ".heic")]
    return max(derivs, key=lambda p: p.stat().st_size) if derivs else None


missing = 0
for line in sys.stdin:
    uuid = line.strip()
    if not uuid:
        continue
    best = original(uuid) or derivative(uuid)
    if best:
        print(best)
    else:
        missing += 1
        print(f"MISSING {uuid}", file=sys.stderr)
if missing:
    print(f"{missing} uuids have no local file", file=sys.stderr)
