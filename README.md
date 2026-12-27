# photo-skill

A [Claude Code](https://claude.com/claude-code) skill for working with an Apple Photos library (or
any folder of images) on a Mac: find photos by date, place, person or **what's in them**, look at
hundreds at a time, find near-duplicates, download originals from iCloud, and, only when asked,
import files and fix dates. Everything runs on your Mac. Nothing is uploaded except what you choose
to show the model. Its companion, [video-skill](https://github.com/kylefritz/video-skill), turns
what you find into a film.

![Searching 1,137 trip photos for "a red torii gate"](docs/img/search-torii.jpg)

*Top 8 for `search "a red torii gate"` over a trip's worth of photos. The model then reads the
sheet and answers by tile id. Note 0007, which is a grey concrete torii: the ranking gets the
concept, and the model reading the sheet catches "not red".*

## The idea: code ranks, the model judges

A coding agent can read images, but not 100,000 of them. So the skill splits the work:

1. **Narrow with code.** SQL on a snapshot of the Photos database (dates, places, albums, people,
   shared vs. your own), Apple's own on-device labels and captions, and a private embedding index
   that ranks every photo against a text description or example photos.
2. **Look with the model.** The candidates become *contact sheets*: labeled grids, 30 to a page.
   The agent reads them like a person flipping through prints, or fans out to subagents for
   thousands, each writing one verdict per tile id.
3. **Check with code.** `check_verdicts.py` fails on missing, duplicate or invented ids, and flags
   sheets where every tile got the same answer, which usually means a subagent skimmed.

## Install

```bash
git clone https://github.com/kylefritz/photo-skill ~/code/photo-skill
ln -s ~/code/photo-skill ~/.claude/skills/photo-skill
```

Then ask Claude to "set up the photo skill". It runs `scripts/setup.sh`, which checks
[uv](https://docs.astral.sh/uv/) and sqlite3, and whether it can read the library. Only you can grant macOS
permissions, so Claude walks you through them: **Full Disk Access** for the app Claude runs in, to read the
library, and later one **Allow Full Access** click the first time you want a full-size original. Then just
ask for things:

- "find the photos from my trip to Lisbon with the tiled buildings"
- "how many photos did I take in 2019, and where was I on June 3rd?"
- "find near-duplicates from last weekend and show me which to keep"
- "pick the 20 best photos of the garden for a slideshow"

## Search by what's in the picture

```bash
sh scripts/photo_index.sh build                                # first build ~1 h per 100k photos; then only new ones
sh scripts/photo_index.sh search "a bowl of ramen" 60          # id<TAB>score, best first
sh scripts/photo_index.sh like examples.txt 60                 # more like these
sh scripts/photo_index.sh query --text "a pagoda" --minus "people" --within trip.txt
sh scripts/photo_index.sh build ~/Pictures/scans               # or any folder of images
```

![Three more searches over the same photos](docs/img/search-more.jpg)

*Each panel is real output. The night-street query asked for Tokyo, but tiles 0003-0004 are a
canal in Osaka: the embedding matches how a place looks, not which city it is. Places come from
SQL (`--within`), not from the query text.*

![Nearest neighbours of one photo, with cosine scores](docs/img/like-pagoda.jpg)

*`like` with one example. A retake of the same spot scores 0.948; the same garden from elsewhere
0.91-0.93; other temple ponds with reflections ~0.85. These bands are what near-duplicate detection is
built on.*

### How the index is built

| Choice | Why |
|---|---|
| **SigLIP 2** (`google/siglip2-base-patch16-224`, Apache-2.0) via Hugging Face transformers, fp16 on the Apple GPU (MPS) | Strong zero-shot retrieval for its size, runs fast on a laptop. Swappable (below). |
| Embed **local previews**, not originals | With "Optimize Mac Storage" most originals live only in iCloud; every photo keeps a small local preview, and 224 px is all the model sees anyway. Nothing is downloaded to build the index. |
| **Flat float16 `.npy` chunks** + a parallel id list, exact cosine search | 100k × 768 is ~150 MB and one matrix multiply (~30 ms). An ANN index (HNSW, IVF) only starts to pay off around a million vectors; below that it adds a dependency and approximate results for no speed you'd notice. |
| **No metadata in the index** | Dates, places, albums and people already live in `Photos.sqlite`. Filter there, write the ids to a file, pass `--within`. One source of truth. |
| Chunks of 4,096, ids already indexed are skipped | Interrupt it any time; re-running adds only what's new. A launchd job (`install-nightly`) adds each day's photos at 3:30. |
| `model.txt` stored with the index | Vectors from two models aren't comparable; a build refuses to mix them. |
| Text queries load only the tokenizer | Newer transformers refuse to build SigLIP's full processor without Pillow even for text; loading just the tokenizer avoids that and is faster. |

Measured on an M4 Mac mini: **~28 photos/s** from a Photos library (65 min for ~106k) and **~70/s**
from a folder of JPEGs.

**Reading the scores.** Text-to-photo cosines from SigLIP are small, 0.10-0.20 for a good match,
because it's trained with a sigmoid loss. Only their order means anything, so never threshold
them. Photo-to-photo, with the base model: ≥ 0.97 is the same shot, ≥ 0.95 the same moment (bursts,
retakes), ~0.90 the same place in a different shot, ~0.85 the same kind of scene.

**Phrasing.** Write queries like captions ("a bowl of ramen"), not keywords. Several `--text`
phrasings are averaged; `--minus` pushes a concept away. Compositional queries ("noodles *next to*
a glass of beer") are the weak spot of every CLIP-style model: expect the main noun to be right
and the relation to be hit or miss, and let the model judge the sheet.

### Choosing a model

Set `PHOTO_INDEX_MODEL` before `build`, in a fresh `PHOTO_INDEX_DIR`. Any SigLIP / SigLIP 2
checkpoint loads the same way.

| Model | Speed here (M4, MPS fp16) | What we saw | License |
|---|---|---|---|
| `google/siglip2-base-patch16-224` (**default**) | ~70 photos/s (folder), ~28/s (Photos library) | 8/8 relevant in the top 8 for torii, pagodas, ramen, bamboo and night streets | Apache-2.0 |
| `google/siglip2-so400m-patch14-384` | **~4 photos/s**: ~17× slower, ~7 h per 100k | top 8 for "noodles next to a beer": 8/8 noodle dishes vs. 5/8 for base, same 3/8 with both; no clear gain on simpler queries | Apache-2.0 |

Published benchmarks favour the bigger model (about 6 points higher ImageNet zero-shot accuracy,
about 4 points higher COCO text-to-image recall@1, per the [SigLIP 2 paper](https://arxiv.org/abs/2502.14786)),
and in [Immich](https://docs.immich.app/features/searching)'s model table a SigLIP 2 so400m
checkpoint has the highest English recall. On a personal library, where the agent reads the top results
anyway, the base model's speed won. Other families worth knowing, not wired up here: Meta's
[Perception Encoder](https://huggingface.co/facebook/PE-Core-L14-336) (Apache-2.0), Apple's
[MobileCLIP2](https://github.com/apple/ml-mobileclip) (fast, but a research-use license), and
VLM-based embedders such as [Qwen3-VL-Embedding](https://huggingface.co/Qwen/Qwen3-VL-Embedding-2B)
(better at compositional queries, much heavier).

### Apple's own analysis, for free

Photos already runs scene classification, captioning and reverse geocoding on-device.
`scripts/photo_meta.py` dumps it via [osxphotos](https://github.com/RhetTbull/osxphotos) to a JSONL
you can grep: labels, an AI caption, place name, named people, aesthetic score. It's a different
signal from the embedding:

| On the same 1,138 photos | Apple metadata | Embedding index |
|---|---|---|
| "torii" | 7 photos mention a torii or gate in caption or labels | top 8 were all torii |
| "shrine" | place names like "… Shrine" found 57 photos, by *where*, not what's in them | (no notion of place) |
| captions | generic: "a group of people standing in front of a building" | — |
| text in the photo (OCR field) | empty for all 1,138 on macOS 26; `photo_text.py` reads it from Photos' search database instead | — |

Use metadata for *where* and *who*, the index for *what it looks like*, and the model for the
final call.

## Privacy

- The index, the metadata dump and the contact sheets stay on your Mac
  (`~/Library/Application Support/photo-skill/`, or your session's scratch folder), never in git.
- The skill never opens the live `Photos.sqlite` (it queries one shared APFS clone), and is read-only
  unless you ask for an import, a date fix, Hidden or Favorite in that conversation.
- The model sees the sheets it reads. If that matters for a set of photos, say so.
- Before anything leaves your Mac, re-save it without EXIF (GPS). And **look at full size**:
  Photos' face index said every photo in this README's trip set had no faces, yet several had
  strangers' faces that only showed up at full resolution. The screenshots here were checked by eye.

## Usage log (off by default)

If the folder `~/.local/state/skill-events` exists, the scripts add one line per run to
`apple-photos.jsonl` there: step, success, milliseconds, counts and an error class. Never ids, paths,
queries or anything from a photo, and nothing is sent anywhere. The scripts never create the folder, so
unless you do, nothing is logged. It's how the skill's author finds what to fix.

## What's in here

| File | What it does |
|---|---|
| `SKILL.md` | the instructions Claude follows |
| `reference.md` | Photos.sqlite schema notes and queries, osxphotos, PhotoKit |
| `scripts/snapshot.sh` | one shared, self-refreshing APFS clone of the Photos database to query safely |
| `scripts/photo_text.py` | fast search over the words Photos already has: text in pictures, labels, places, people |
| `scripts/captions.py` | the captions people typed on their photos, read live from the snapshot; contact sheets print them too |
| `scripts/uuid_sheets.sh`, `local_files.py`, `sheets.py` | ids → best local file → labeled contact sheets + manifest |
| `scripts/check_verdicts.py` | verifies a model pass covered every tile exactly once |
| `scripts/photo_index.sh`, `index_build.py`, `index_search.py`, `index_runner.c` | the embedding index, search, and nightly job |
| `scripts/photo_meta.py` | Apple's labels, captions, places and people as JSONL |
| `scripts/photokit.sh`, `photokit.swift` | a small app that holds the Photos permission: download originals from iCloud, import files, set Hidden/Favorite |
| `helper/`, `scripts/package-helper.sh` | that app ready-made, signed with a Developer ID and notarized by Apple; the maintainer's script that makes it |
| `scripts/event.sh`, `test_*` | optional local usage log (below); tests that need no Photos library |
| `scripts/import.py`, `set_dates.py` | write operations, only on request |
| `scripts/setup.sh` | checks and installs prerequisites; `--permissions` reports what macOS allows right now; `--mcp` adds the optional [apple-photos-mcp](https://www.npmjs.com/package/apple-photos-mcp) server (pinned, hash-checked) |

**About the helper app.** `photokit.sh` installs the signed copy from `helper/` only if it was built from
the `photokit.swift` in this repo and its signature checks out. To compile your own instead, run
`PHOTO_HELPER_COMPILE=1 sh scripts/photokit.sh build`. Once you click Allow Full Access, any program
running under your account can launch the helper and use its access, which includes importing photos,
changing dates, and marking photos hidden or favorite. To take that back, turn it off in System Settings →
Privacy & Security → Photos.

Requires macOS (tested on macOS 26, Apple Silicon), and uv. The nightly index job also needs the Xcode Command Line Tools. Folder
indexing and contact sheets also work for plain image folders on any Mac.

## Companion: video-skill

[**video-skill**](https://github.com/kylefritz/video-skill) turns photos found here into a film,
and reads video the way this skill reads photos: frames on timestamped contact sheets, judged by
the model. The demo film in its README was cut from the same trip photos shown above. The two
skills hand off to each other, so install both:

```bash
git clone https://github.com/kylefritz/video-skill ~/code/video-skill
ln -s ~/code/video-skill ~/.claude/skills/video-skill
```

## License

MIT. See [LICENSE](LICENSE).
