"""uv run --no-project --with pytest pytest -q test_captions.py  (no Photos library needed)"""
import importlib.util
import sqlite3
from pathlib import Path

import pytest

spec = importlib.util.spec_from_file_location("captions", Path(__file__).with_name("captions.py"))
cap = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cap)


@pytest.fixture
def con():
    c = sqlite3.connect(":memory:")
    c.executescript("""create table ZASSET(Z_PK, ZUUID, ZDATECREATED, ZTRASHEDSTATE);
      create table ZADDITIONALASSETATTRIBUTES(Z_PK, ZASSET, ZORIGINALFILENAME, ZTITLE);
      create table ZASSETDESCRIPTION(ZASSETATTRIBUTES, ZLONGDESCRIPTION);""")
    for i, (uuid, trashed, title, text) in enumerate([
            ("NEW", 0, None, "Open junction box\nhole to switch\ttop right"), ("OLD", 0, "Panel", "electrical panel"),
            ("NONE", 0, None, None), ("BLANK", 0, None, "  "), ("GONE", 1, None, "junction box")]):
        c.execute("insert into ZASSET values(?,?,?,?)", (i, uuid, 1000 - i, trashed))
        c.execute("insert into ZADDITIONALASSETATTRIBUTES values(?,?,?,?)", (i + 50, i, f"{uuid}.HEIC", title))
        if text is not None:
            c.execute("insert into ZASSETDESCRIPTION values(?,?)", (i + 50, text))
    return c


def test_only_asked_for_photos_oldest_first(con):
    assert [r[2] for r in cap.captions(con, ["NEW", "OLD", "NONE", "BLANK", "GONE"])] == ["OLD", "NEW"]
    assert [r[2] for r in cap.captions(con, ["NEW"])] == ["NEW"]
    assert cap.captions(con, []) == []


def test_a_caption_stays_on_one_line_and_keeps_its_title(con):
    text = {r[2]: r[3] for r in cap.captions(con)}
    assert text["NEW"] == "Open junction box / hole to switch top right"
    assert text["OLD"] == "[title: Panel] electrical panel"


def test_search_needs_every_word_and_skips_the_trash(con):
    assert [r[2] for r in cap.captions(con, words=["JUNCTION", "switch"])] == ["NEW"]
    assert cap.captions(con, words=["junction", "panel"]) == []
