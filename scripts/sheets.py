"""Contact sheets for a model to read: labeled grids of images plus a manifest mapping each label to its file.

usage: uv run --with pillow python -I sheets.py OUT_DIR INPUT [INPUT ...] [--cols 6] [--rows 5] [--tile 236]
  INPUT is an image file, a folder (searched recursively), or - to read one path per line from stdin.
  HEIC goes through sips. Videos, missing files (iCloud-only originals) and unreadable files are listed
  in the manifest under "skipped", never silently dropped.

Writes OUT_DIR/sheet_NNN.jpg and OUT_DIR/manifest.json:
  {"tiles": [{"id": "0001", "sheet": 1, "file": "/abs/path.jpg"}, ...], "skipped": [{"file", "why"}]}
Ids are short and global (not per sheet) so a model can't confuse two sheets' tiles; check the model's
answers with check_verdicts.py.
"""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont, ImageOps

IMAGES = {".jpg", ".jpeg", ".png", ".heic", ".heif", ".tif", ".tiff", ".gif", ".bmp", ".webp"}
VIDEOS = {".mov", ".mp4", ".m4v", ".avi", ".3gp"}


def opt(args, name, default):
    if name in args:
        i = args.index(name)
        val = args[i + 1]
        del args[i:i + 2]
        return int(val)
    return default


def collect(inputs):
    files = []
    if "-" in inputs:
        inputs = [i for i in inputs if i != "-"] + [l.strip() for l in sys.stdin if l.strip()]
    for p in map(Path, inputs):
        if p.is_dir():
            files += sorted(f for f in p.rglob("*") if f.is_file() and not f.name.startswith("."))
        else:
            files.append(p)
    return [f.resolve() for f in files]


def load(path, tmp):
    if path.suffix.lower() in (".heic", ".heif"):
        out = Path(tmp) / "heic.jpg"
        subprocess.run(["sips", "-s", "format", "jpeg", str(path), "--out", str(out)], capture_output=True, check=True)
        path = out
    return ImageOps.exif_transpose(Image.open(path)).convert("RGB")  # show it the way Photos shows it


def main():
    args = sys.argv[1:]
    cols, rows, tile = opt(args, "--cols", 6), opt(args, "--rows", 5), opt(args, "--tile", 236)
    if len(args) < 2:
        sys.exit(__doc__)
    out, files = Path(args[0]), collect(args[1:])
    out.mkdir(parents=True, exist_ok=True)
    font = ImageFont.load_default(size=max(14, tile // 11))
    label_h = font.size + 8
    per = cols * rows
    width = max(4, len(str(len(files))))

    tiles, skipped, thumbs = [], [], []
    with tempfile.TemporaryDirectory() as tmp:
        for f in files:
            ext = f.suffix.lower()
            if not f.exists():
                skipped.append({"file": str(f), "why": "not on disk (iCloud-only original?)"})
                continue
            if ext in VIDEOS or ext not in IMAGES:
                skipped.append({"file": str(f), "why": "video" if ext in VIDEOS else "not an image"})
                continue
            try:
                im = load(f, tmp)
            except Exception as e:
                skipped.append({"file": str(f), "why": f"unreadable: {e}"})
                continue
            im.thumbnail((tile, tile))
            thumbs.append((f, im))

    for n, (f, im) in enumerate(thumbs):
        sheet_no, cell = n // per + 1, n % per
        if cell == 0:
            if n:
                sheet.save(out / f"sheet_{sheet_no - 1:03d}.jpg", quality=85)
            sheet = Image.new("RGB", (cols * (tile + 4), rows * (tile + label_h + 4)), "white")
            draw = ImageDraw.Draw(sheet)
        tid = f"{n + 1:0{width}d}"
        x, y = (cell % cols) * (tile + 4), (cell // cols) * (tile + label_h + 4)
        draw.rectangle([x, y, x + tile + 2, y + tile + label_h + 2], outline="#bbb")
        draw.text((x + 4, y + 2), tid, fill="red", font=font)
        sheet.paste(im, (x + 1 + (tile - im.width) // 2, y + label_h + (tile - im.height) // 2))
        tiles.append({"id": tid, "sheet": sheet_no, "file": str(f)})
    if thumbs:
        sheet.save(out / f"sheet_{tiles[-1]['sheet']:03d}.jpg", quality=85)

    (out / "manifest.json").write_text(json.dumps({"tiles": tiles, "skipped": skipped}, indent=1))
    sheets = tiles[-1]["sheet"] if tiles else 0
    print(f"{len(tiles)} tiles on {sheets} sheets in {out}; {len(skipped)} skipped (see manifest.json)")


if __name__ == "__main__":
    main()
