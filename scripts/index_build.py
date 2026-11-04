"""Build or update the photo search index: one image-text embedding per photo.

usage: uv run --no-project --with torch --with transformers --with pillow --with numpy --with sentencepiece \
         --with protobuf python -I index_build.py SOURCE [--limit N]

SOURCE is either
  - a Photos.sqlite snapshot made by snapshot.sh (never the live database). Every non-trashed item is
    indexed from its local preview: your photos, shared-album and Messages items, and videos (by their
    poster frame). Nothing is downloaded from iCloud. Ids are Photos UUIDs.
  - a folder of images (searched recursively). Ids are absolute file paths. HEIC needs --with pillow-heif.

Store: $PHOTO_INDEX_DIR (default ~/Library/Application Support/photo-skill/index), outside every git
checkout so private vectors never get committed. Layout:
  model.txt        the embedding model id; a run refuses to mix vectors from two models
  source.txt       what was indexed (the library path or the folder)
  chunk_NNNN.npy   float16, L2-normalized, one row per item
  chunk_NNNN.txt   ids, same order
A run embeds only ids that no chunk has yet and writes new chunks of up to 4,096, so an interrupted
run keeps what it finished. Items deleted later are dropped at search time, not here.

Model: $PHOTO_INDEX_MODEL, default google/siglip2-base-patch16-224 (measured: ~28 photos/s on an M4,
about an hour per 100k). Other SigLIP / SigLIP 2 checkpoints on Hugging Face load the same way, e.g.
google/siglip2-so400m-patch14-384 for better recall at several times the cost.
"""
import os
import sqlite3
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
import torch
from PIL import Image, ImageOps

MODEL = os.environ.get("PHOTO_INDEX_MODEL") or "google/siglip2-base-patch16-224"
STORE = Path(os.environ.get("PHOTO_INDEX_DIR") or Path.home() / "Library/Application Support/photo-skill/index")
LIB = Path(os.environ.get("PHOTOS_LIBRARY") or Path.home() / "Pictures/Photos Library.photoslibrary")
IMAGES = {".jpg", ".jpeg", ".png", ".heic", ".heif", ".webp", ".tif", ".tiff", ".bmp", ".gif"}
CHUNK, BATCH = 4096, 64


def photos_items(db):
    """Ids of every non-trashed item, newest first, and a function from id to its local preview."""
    roots = [LIB, *sorted(p for p in (LIB / "scopes").glob("*") if p.is_dir())]

    def preview(uuid):  # the smallest derivative is still >= 224 px, which is all the model needs
        for root in roots:
            for sub in ("derivatives/masters", "derivatives"):
                found = sorted((root / "resources" / sub / uuid[0]).glob(f"{uuid}_*.jp*g"))
                if found:
                    return found[0]
        return None

    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    uuids = [r[0] for r in con.execute("select ZUUID from ZASSET where ZTRASHEDSTATE=0 order by ZDATECREATED desc")]
    return uuids, preview


def folder_items(folder):
    paths = sorted(str(p.resolve()) for p in Path(folder).rglob("*")
                   if p.suffix.lower() in IMAGES and not p.name.startswith("."))
    return paths, Path


def load(p):
    try:
        if p.suffix.lower() in (".heic", ".heif"):
            from pillow_heif import register_heif_opener
            register_heif_opener()
        return ImageOps.exif_transpose(Image.open(p)).convert("RGB")
    except Exception:
        return None


def feats(out):  # newer transformers return a ModelOutput, older a tensor
    return out if isinstance(out, torch.Tensor) else out.pooler_output


def check_store(source):
    STORE.mkdir(parents=True, exist_ok=True)
    for name, want in (("model.txt", MODEL), ("source.txt", source)):
        f = STORE / name
        if f.exists() and f.read_text().strip() != want:
            sys.exit(f"{STORE} was built from {name[:-4]} {f.read_text().strip()!r}, not {want!r}. "
                     f"Use another PHOTO_INDEX_DIR, or delete the old index to rebuild it.")
        f.write_text(want + "\n")


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    src = Path(sys.argv[1])
    limit = int(sys.argv[sys.argv.index("--limit") + 1]) if "--limit" in sys.argv else None
    if src.is_dir():
        ids, locate = folder_items(src)
        check_store(str(src.resolve()))
    else:
        ids, locate = photos_items(src)
        check_store(str(LIB))

    done = {u for f in STORE.glob("chunk_*.txt") for u in f.read_text().splitlines() if u}
    todo = [u for u in ids if u not in done][:limit]
    print(f"{len(done)} already indexed, {len(todo)} to add (model {MODEL})", flush=True)
    if not todo:
        return

    from transformers import AutoModel, AutoProcessor
    dev = "mps" if torch.backends.mps.is_available() else "cuda" if torch.cuda.is_available() else "cpu"
    dtype = torch.float32 if dev == "cpu" else torch.float16
    model = AutoModel.from_pretrained(MODEL, dtype=dtype).to(dev).eval()
    proc = AutoProcessor.from_pretrained(MODEL)
    n_chunk = len(list(STORE.glob("chunk_*.npy")))
    pool = ThreadPoolExecutor(8)
    t0, total, unindexed = time.time(), 0, []

    for c in range(0, len(todo), CHUNK):
        part = todo[c:c + CHUNK]
        paths = list(pool.map(locate, part))
        vecs, kept = [], []
        for b in range(0, len(part), BATCH):
            batch = list(zip(part[b:b + BATCH], paths[b:b + BATCH]))
            unindexed += [u for u, p in batch if not p]
            items = [(u, p) for u, p in batch if p]
            ims = list(pool.map(load, [p for _, p in items]))
            unindexed += [u for (u, _), im in zip(items, ims) if im is None]
            keep = [(u, im) for (u, _), im in zip(items, ims) if im is not None]
            if not keep:
                continue
            with torch.no_grad():
                x = proc(images=[im for _, im in keep], return_tensors="pt").to(dev)
                e = feats(model.get_image_features(pixel_values=x["pixel_values"].to(dtype)))
            vecs.append(torch.nn.functional.normalize(e.float(), dim=-1).cpu().numpy().astype(np.float16))
            kept += [u for u, _ in keep]
        if not vecs:
            continue
        n_chunk += 1
        np.save(STORE / f"chunk_{n_chunk:04d}.npy", np.concatenate(vecs))
        (STORE / f"chunk_{n_chunk:04d}.txt").write_text("\n".join(kept) + "\n")
        total += len(kept)
        rate = total / (time.time() - t0)
        print(f"  chunk {n_chunk}: {total}/{len(todo)} at {rate:.0f}/s, "
              f"~{(len(todo) - total) / rate / 60:.0f} min left", flush=True)
    (STORE / "unindexed.txt").write_text("".join(u + "\n" for u in unindexed))
    print(f"added {total} in {(time.time() - t0) / 60:.1f} min; {len(unindexed)} had no readable preview "
          f"(listed in {STORE / 'unindexed.txt'})", flush=True)


if __name__ == "__main__":
    main()
