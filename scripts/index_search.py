"""Search the photo index by text or by example photos. Read-only.

usage: uv run --no-project --with torch --with transformers --with numpy --with sentencepiece --with protobuf \
         python -I index_search.py [SNAPSHOT_DB] QUERY... [--within IDS.txt] [--top 60]

QUERY is any mix of
  --text "a red torii gate"   repeat it to average several phrasings of one idea
  --minus "people"            push results away from this (rclip-style negative query)
  --like IDS.txt              nearest to any one of these example ids (closest match, not the average,
                              so a varied set of examples still finds photos like any one of them)
--within IDS.txt keeps only these ids: pre-filter by date, place, album or person in SQL, then rank.

Prints "id<TAB>score" best first; pipe the id column to uuid_sheets.sh (Photos) or sheets.py (folders).
SNAPSHOT_DB (a snapshot.sh clone) is needed for a Photos index, to drop items trashed since indexing;
a folder index drops files that no longer exist instead.

Scores are cosine similarities. Text-to-photo scores from SigLIP are small (0.10-0.20 for a good
match); only their order means anything. Photo-to-photo, with the default model: >= 0.97 same shot,
>= 0.95 same moment (bursts, retakes), ~0.90 same place in a different shot.

As a module: load(snapshot) -> (ids, vectors); text_vector(q); like_scores(V, rows).
"""
import os
import sqlite3
import sys
from pathlib import Path

import numpy as np

STORE = Path(os.environ.get("PHOTO_INDEX_DIR") or Path.home() / "Library/Application Support/photo-skill/index")


def model_id():
    f = STORE / "model.txt"
    return f.read_text().strip() if f.exists() else "google/siglip2-base-patch16-224"


def load(snapshot=None):
    """All indexed vectors minus items deleted since they were indexed."""
    if not any(STORE.glob("chunk_*.npy")):
        sys.exit(f"no photo index in {STORE}; build one with: sh photo_index.sh build (see SKILL.md)")
    source = (STORE / "source.txt").read_text().strip() if (STORE / "source.txt").exists() else ""
    if Path(source).is_dir() and not source.endswith(".photoslibrary"):
        alive = os.path.exists
    else:
        if not snapshot:
            sys.exit("this index is of a Photos library: pass a snapshot.sh clone as the first argument")
        con = sqlite3.connect(f"file:{snapshot}?mode=ro", uri=True)
        live = {r[0] for r in con.execute("select ZUUID from ZASSET where ZTRASHEDSTATE=0")}
        alive = live.__contains__
    ids, mats = [], []
    for npy in sorted(STORE.glob("chunk_*.npy")):
        chunk = [l for l in npy.with_suffix(".txt").read_text().splitlines() if l]
        keep = np.array([alive(u) for u in chunk])
        mats.append(np.load(npy)[keep])
        ids += [u for u, k in zip(chunk, keep) if k]
    return ids, np.concatenate(mats).astype(np.float32)


_model = None


def text_vector(query):
    """Unit text embedding. Loads only the tokenizer: the image processor would need Pillow/torchvision."""
    global _model
    import torch
    from transformers import AutoModel, AutoTokenizer
    if _model is None:
        _model = (AutoModel.from_pretrained(model_id()).eval(), AutoTokenizer.from_pretrained(model_id()))
    model, tok = _model
    with torch.no_grad():  # SigLIP was trained on text padded to 64 tokens; match it
        t = tok([query], padding="max_length", max_length=64, truncation=True, return_tensors="pt")
        out = model.get_text_features(**t)
        v = (out if isinstance(out, torch.Tensor) else out.pooler_output)[0].numpy()
    return v / np.linalg.norm(v)


def like_scores(V, rows, block=8192):
    """For every photo, cosine similarity to its nearest example (rows = indexes of the examples)."""
    E = V[rows]
    best = np.empty(len(V), dtype=np.float32)
    for i in range(0, len(V), block):
        best[i:i + block] = (V[i:i + block] @ E.T).max(axis=1)
    return best


def values(args, flag):
    return [args[i + 1] for i, a in enumerate(args) if a == flag]


def read_ids(path):
    return {l.strip() for l in Path(path).read_text().splitlines() if l.strip()}


def main():
    args = sys.argv[1:]
    if not args or args[0] in ("-h", "--help"):
        sys.exit(__doc__)
    snapshot = args[0] if not args[0].startswith("--") else None
    top = int(values(args, "--top")[0]) if "--top" in args else 60
    texts, minus, likes = values(args, "--text"), values(args, "--minus"), values(args, "--like")
    if not (texts or likes):
        sys.exit("give at least one --text or --like")
    ids, V = load(snapshot)

    scores = np.zeros(len(V), dtype=np.float32)
    if texts:  # average the phrasings, then score
        q = np.mean([text_vector(t) for t in texts], axis=0)
        scores += V @ (q / np.linalg.norm(q))
    examples = []
    for f in likes:
        want = read_ids(f)
        examples += [i for i, u in enumerate(ids) if u in want]
    if likes:
        if not examples:
            sys.exit("none of the --like ids are in the index")
        scores += like_scores(V, examples)
    for t in minus:
        scores -= 0.5 * (V @ text_vector(t))

    if examples:
        scores[examples] = -9  # don't return the examples themselves
    if "--within" in args:
        allow = read_ids(values(args, "--within")[0])
        scores[[i for i, u in enumerate(ids) if u not in allow]] = -9
    for i in np.argsort(-scores)[:top]:
        if scores[i] <= -9:
            break
        print(f"{ids[i]}\t{scores[i]:.4f}")


if __name__ == "__main__":
    main()
