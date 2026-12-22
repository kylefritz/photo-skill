# Photos.sqlite and osxphotos reference

Checked against Photos database version 5001 on macOS 26 (2026-10). Apple changes this schema
between releases, so confirm a column exists before trusting a query. Run every query on the shared
snapshot (`sh scripts/snapshot.sh` prints its path), never the live file.

## Dates

`ZASSET.ZDATECREATED` is seconds since 2001-01-01 UTC. Convert and compare as a string:

```sql
where datetime(a.ZDATECREATED+978307200,'unixepoch','localtime') >= '2019-06-01'
  and datetime(a.ZDATECREATED+978307200,'unixepoch','localtime') <  '2019-06-08'
```

## ZASSET columns worth knowing

| Column | Meaning |
|---|---|
| `ZUUID` | asset UUID (osxphotos `uuid`; the PhotoKit localIdentifier is `UUID/L0/001`) |
| `ZDIRECTORY`, `ZFILENAME` | original at `originals/<ZDIRECTORY>/<ZFILENAME>`, *if* it's on disk |
| `ZKIND` | 0 photo, 1 video |
| `ZTRASHEDSTATE` | 1 = in Recently Deleted (filter with `= 0`) |
| `ZHIDDEN`, `ZFAVORITE` | 0/1 |
| `ZSAVEDASSETTYPE` | 6 own iCloud library, 3 imported, 4 shared album, 12 Shared with You (Messages) |
| `ZCLOUDLOCALSTATE` | **not** "original on disk": it can be 1 for every photo while ~1% of originals are local. Check the file; previews are in `resources/derivatives/**/<UUID>_*` |
| `ZLATITUDE`, `ZLONGITUDE` | -180.0 when unknown |
| `ZISDETECTEDSCREENSHOT` | 1 = screenshot |
| `ZCURATIONSCORE`, `ZOVERALLAESTHETICSCORE` | Apple's own quality scores (higher is better) |

More scores are in `ZCOMPUTEDASSETATTRIBUTES` (`ZASSET` = asset pk): `ZHARMONIOUSCOLORSCORE`,
`ZLIVELYCOLORSCORE`, `ZPLEASANTPATTERNSCORE`, `ZFAILURESCORE`. `ZADDITIONALASSETATTRIBUTES` has
`ZORIGINALFILENAME`, `ZORIGINALFILESIZE`, `ZTIMEZONEOFFSET` and `ZIMPORTEDBY` (1 or 2 with bundle
`com.apple.camera`, or null = own camera; 3, 8 or 12 = another app; 0 = imported).

## A place, by bounding box

```sql
-- a trip: everything inside a country-sized box, own photos only, no faces detected
select a.ZUUID from ZASSET a
where a.ZTRASHEDSTATE = 0 and a.ZKIND = 0 and a.ZSAVEDASSETTYPE in (3, 6)
  and a.ZLATITUDE between 24 and 46 and a.ZLONGITUDE between 123 and 146
  and not exists (select 1 from ZDETECTEDFACE f where f.ZASSETFORFACE = a.Z_PK);
```

Near one address: `abs(ZLATITUDE - LAT) < 0.0005 and abs(ZLONGITUDE - LNG) < 0.0006` is about 50 m
at mid latitudes.

## Albums

The join table's name has version-specific numbers. Find it first:
`select name from sqlite_master where name like 'Z\_%ASSETS' escape '\';`. On version 5001 it was
`Z_33ASSETS` (columns `Z_33ALBUMS` → `ZGENERICALBUM.Z_PK`, `Z_3ASSETS` → `ZASSET.Z_PK`):

```sql
select g.ZTITLE, count(*) from ZGENERICALBUM g
join Z_33ASSETS j on j.Z_33ALBUMS = g.Z_PK join ZASSET a on a.Z_PK = j.Z_3ASSETS
where a.ZTRASHEDSTATE = 0 group by 1 order by 2 desc;
```

## People

```sql
select p.ZFULLNAME, count(distinct f.ZASSETFORFACE) from ZDETECTEDFACE f
join ZPERSON p on p.Z_PK = f.ZPERSONFORFACE where p.ZFULLNAME <> '' group by 1 order by 2 desc;
```

The owner is usually the top "person" in their own library; leave them out of "who was there"
unless asked:

```sql
select p.ZFULLNAME, count(distinct a.Z_PK) n from ZASSET a
join ZDETECTEDFACE f on f.ZASSETFORFACE = a.Z_PK join ZPERSON p on p.Z_PK = f.ZPERSONFORFACE
where a.ZTRASHEDSTATE = 0 and p.ZFULLNAME not in ('', 'Owner Name')
  and datetime(a.ZDATECREATED+978307200,'unixepoch','localtime') >= '2024-10-31'
  and datetime(a.ZDATECREATED+978307200,'unixepoch','localtime') <  '2024-11-01'
group by 1 order by 2 desc;
```

Names come from the owner's own tagging, so expect nicknames, pets and single names.
`ZDETECTEDFACE` also has `ZGLASSESTYPE` (2 = sunglasses), `ZEYESSTATE` (2 = open), and the face
center and size, with the origin at the bottom-left.

## osxphotos

CLI (always pass `--library`; `--mute` keeps progress lines out of stdout):

```bash
L="$HOME/Pictures/Photos Library.photoslibrary"
uvx --from osxphotos osxphotos query --library "$L" --mute --person "Jane Doe" --year 2024 --json
uvx --from osxphotos osxphotos query --library "$L" --mute --place Lisbon --count
uvx --from osxphotos osxphotos export OUT --library "$L" --uuid-from-file uuids.txt --convert-to-jpeg
```

`export` writes only to the destination. Without `--download-missing` it skips iCloud-only
originals; report how many were skipped.

Python API, loading the library once for many lookups:

```python
# uv run --no-project --with osxphotos script.py
import osxphotos
db = osxphotos.PhotosDB(dbfile=str(Path.home() / "Pictures/Photos Library.photoslibrary"))
for p in db.photos(persons=["Jane Doe"], movies=False, from_date=..., to_date=...):
    p.uuid, p.date, p.place, p.labels, p.ai_caption, p.albums, p.path, p.path_derivatives,
    p.face_info, p.score.overall, p.search_info.city, p.screenshot, p.hidden
```

When `p.path` is None (iCloud only), use the largest of `p.path_derivatives` that exists.
Verified on osxphotos 0.78: `labels`, `ai_caption`, `score.overall`, `search_info.city` and
`search_info.venues` are populated; `search_info.detected_text` was empty on macOS 26.

## PhotoKit (Swift) notes

- macOS only grants `.readWrite` authorization, even for reading. Fetch-only code is still read-only.
- Set `isNetworkAccessAllowed = false` on image requests, or iCloud originals get downloaded.
- AppleScript can import, set dates and add to albums. It can't set Hidden; PhotoKit can.
- Permissions belong to the app that launched the process (Terminal, Ghostty...), not the script.
  Reading `Photos.sqlite` needs Full Disk Access for that app.

## The optional MCP server

`apple-photos-mcp` (npm, by sweetrb) wraps osxphotos in a resident process: 41 s cold, then
0.1-1.1 s per query, with OCR text search, GPS radius, aesthetic score, labels and thumbnails.
`sh scripts/setup.sh --mcp` installs the reviewed 2.2.5 build (before 2.1.30 it missed changes still in Photos' `-wal`), refuses it if the files' SHA-256
don't match, builds its Python env with uv and registers it read-only. To upgrade, review the new
build's `build/index.js`, then update `MCP_VERSION` and both hashes in `setup.sh`. Its write tools
stay off (they're gated behind `APPLE_PHOTOS_MCP_ENABLE_WRITES=1` and use AppleScript; `photokit
import` is better).

## What was tested

| Option | Result |
|---|---|
| PhotoKit `download` | own iCloud-only originals: 20 in 34 s (1.7 s each). Shared-album original in 1.7 s. Messages items are invisible to PhotoKit. |
| osxphotos `export --download-missing` on a Messages item | "Did not find any photos to export": Messages items are preview-only |
| PhotoKit `import` | 2 files into a new album; a fresh snapshot showed both present, `ZSAVEDASSETTYPE` 3, original filenames kept. Not yet run at scale. |
| PhotoKit `date` | not run |
| SigLIP 2 base on previews, MPS fp16 | full build of ~106k items in 65 min (~28/s); folder of 1,137 JPEGs at ~70/s. Text search spot checks (top 12 judged by eye): receipts 12/12, dancing at night 12/12, whiteboards ~9/12, storefronts 12/12; top 8 for torii, pagodas, ramen, bamboo, night streets 8/8 each. |
