"""uv run --no-project --with pytest pytest -q test_photo_text.py  (no Photos library needed)"""
import importlib.util
import sqlite3
from pathlib import Path
from types import SimpleNamespace

import pytest

spec = importlib.util.spec_from_file_location("photo_text", Path(__file__).with_name("photo_text.py"))
pt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pt)


@pytest.fixture
def con(tmp_path):
    def row(uuid, date="2024-05-01 10:00", video=0, shared=0, hidden=0, **f):
        return (uuid, date, video, shared, hidden, *(f.get(k, "") for k in pt.FIELDS))
    n = pt.write([row("A", text="Joe's Pizza TOTAL $12.50", place="Brooklyn"), row("B", labels="Receipt ; Document", place="Baltimore"),
                  row("C", labels="Dog", shared=1), row("D", date="2025-05-31 23:30", labels="Dogs", video=1),
                  row("E", labels="Dog", people="José")], tmp_path / "t.sqlite")
    assert n == 5
    live = sqlite3.connect(tmp_path / "live.sqlite")
    live.execute("create table ZASSET(ZUUID, ZTRASHEDSTATE)")
    live.executemany("insert into ZASSET values(?,?)", [("A", 0), ("B", 0), ("C", 0), ("D", 0), ("E", 1)])
    live.commit()
    return sqlite3.connect(f"file:{tmp_path / 't.sqlite'}?mode=ro", uri=True)


def ids(con, q, **kw):
    a = SimpleNamespace(**{"field": None, "since": None, "until": None, "mine": 0, "photos": 0, "videos": 0, "alive": None, "top": 60, **kw})
    hits = pt.find(con, q, a)
    return None if hits is None else sorted(h[0] for h in hits)


def test_words_across_fields_and_one_field(con):
    assert ids(con, "pizza brooklyn") == ["A"]
    assert ids(con, "baltimore", field="place") == ["B"]
    assert ids(con, "baltimore", field="labels") == []


def test_word_endings_and_accents(con):
    assert ids(con, "dog") == ["C", "D", "E"]
    assert ids(con, "jose") == ["E"]


def test_filters(con):
    assert ids(con, "dog", mine=1) == ["D", "E"]
    assert ids(con, "dog", videos=1) == ["D"]
    assert ids(con, "dog", since="2025-05-31", until="2025-05-31") == ["D"]


def test_trashed_photos_are_left_out(con, tmp_path):
    assert ids(con, "dog", alive=str(tmp_path / "live.sqlite")) == ["C", "D"]


def test_punctuation_is_reported_so_search_can_retry_it(con):
    assert ids(con, "joe's") is None
    assert ids(con, '"joe\'s"') == ["A"]


def test_an_empty_build_keeps_the_old_index(tmp_path):
    f = tmp_path / "x.sqlite"
    f.write_text("old")
    with pytest.raises(SystemExit):
        pt.write([], f)
    assert f.read_text() == "old"


def test_reads_photos_own_search_database(tmp_path, monkeypatch):
    import struct
    from uuid import UUID
    monkeypatch.setenv("PHOTO_SKILL_CACHE", str(tmp_path / "cache"))
    lib = tmp_path / "L.photoslibrary"
    (lib / "database/search").mkdir(parents=True)
    psi = sqlite3.connect(lib / "database/search/psi.sqlite")
    psi.executescript("""create table groups(category, content_string); create table ga(groupid, assetid);
      create table assets(uuid_0, uuid_1); insert into groups values(1203,'TOTAL'),(5,'Baltimore'),(1500,'Receipt'),(2700,'x');
      insert into ga values(1,1),(2,1),(3,1),(4,1);""")
    uid = "33229B67-33D8-411E-908B-6833EFD4C4FE"
    psi.execute("insert into assets values(?,?)", struct.unpack("<qq", UUID(uid).bytes))
    psi.commit()
    snap = sqlite3.connect(tmp_path / "snap.sqlite")
    snap.execute("create table ZASSET(ZUUID, ZDATECREATED, ZKIND, ZSAVEDASSETTYPE, ZHIDDEN, ZTRASHEDSTATE)")
    snap.executemany("insert into ZASSET values(?,0,0,4,0,0)", [(uid,), ("no-words",)])
    snap.commit()
    got = list(pt.rows(lib, tmp_path / "snap.sqlite"))
    assert [(r[0], r[3], *r[5:]) for r in got] == [(uid, 1, "TOTAL", "Receipt", "Baltimore", "", "", "")]
