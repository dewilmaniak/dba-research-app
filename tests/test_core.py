from pathlib import Path

from app import scopus
from app.mendeley import _split_author, document_body
from app.pdfs import library_link, match_article, pdf_filename
from app.rankings import AJG_ORDER, VHB_ORDER, load_csv, meets, norm_title


def test_build_query():
    q = scopus.build_query("dynamic capabilities", 2015, 2024, ["BUSI"], ["ar"])
    assert q == ("TITLE-ABS-KEY(dynamic capabilities) AND PUBYEAR > 2014 AND PUBYEAR < 2025 "
                 "AND (SUBJAREA(BUSI)) AND (DOCTYPE(ar)) AND SRCTYPE(j)")
    assert scopus.build_query("AUTH(teece)", raw=True).startswith("AUTH(teece) AND")


def test_parse_entry():
    e = {"eid": "2-s2.0-1", "prism:doi": "10.5465/AMJ.2020.1", "dc:title": "T",
         "dc:creator": "Teece D.J.", "prism:coverDate": "2021-03-01",
         "prism:publicationName": "Academy of Management Journal", "prism:issn": "00014273",
         "citedby-count": "42", "openaccess": "1",
         "link": [{"@ref": "scopus", "@href": "https://scopus/x"}]}
    a = scopus.parse_entry(e)
    assert a["doi"] == "10.5465/amj.2020.1"
    assert a["issn"] == "0001-4273" and a["year"] == 2021 and a["cited_by"] == 42
    assert a["open_access"] is True
    assert a["citedby_url"] == "https://www.scopus.com/inward/citedby.uri?partnerID=HzOxMe3b&scp=1&origin=inward"
    assert a["scopus_url"].endswith("scp=1&origin=inward")
    assert a["scholar_url"] == "https://scholar.google.com/scholar?q=10.5465%2Famj.2020.1"


def test_parse_serial():
    entry = {"dc:title": "AMJ",
             "SJRList": {"SJR": [{"@year": "2025", "$": "10.781"}]},
             "SNIPList": {"SNIP": [{"@year": "2025", "$": "3.994"}]},
             "citeScoreYearInfoList": {"citeScoreCurrentMetric": "19.8"}}
    assert scopus.parse_serial(entry) == {"title": "AMJ", "citescore": 19.8, "sjr": 10.781, "snip": 3.994}


def test_rankings_csv(tmp_path: Path):
    p = tmp_path / "ajg.csv"
    p.write_text("Some header line\nField,Journal Title,ISSN,AJG 2021,AJG 2024\n"
                 "GEN MAN,Academy of Management Journal,0001-4273,4*,4*\n"
                 "ENT-SBM,Journal of Small Business Management,0047-2778,3,3\n"
                 "X,The Journal of Nonsense & Things,,1,\n", encoding="utf-8")
    rl = load_csv(p, "ajg")
    assert rl.lookup(["0001-4273"], None) == "4*"
    assert rl.lookup([None], "Journal of Small Business Management") == "3"
    assert rl.lookup([], "Journal of Nonsense and Things") is None  # empty newest rating


def test_vhb_semicolon(tmp_path: Path):
    p = tmp_path / "vhb.csv"
    p.write_text("Zeitschrift;ISSN;Rating\nStrategic Management Journal;0143-2095;A+\n", encoding="cp1252")
    assert load_csv(p, "vhb").lookup(["0143-2095"], None) == "A+"


def test_meets():
    assert meets("4*", "3", AJG_ORDER) and meets("3", "3", AJG_ORDER) and not meets("2", "3", AJG_ORDER)
    assert not meets(None, "3", AJG_ORDER) and meets(None, None, AJG_ORDER)
    assert meets("A+", "A", VHB_ORDER) and not meets("B", "A", VHB_ORDER)
    assert norm_title("The Journal of X & Y") == "journal of x and y"


def test_pdf_filename():
    a = {"authors": "Teece D.J.", "year": 2021, "title": "Dynamic capabilities: a review!"}
    assert pdf_filename(a) == "Teece_2021_Dynamic_capabilities_a_review.pdf"
    assert pdf_filename({"authors": "van der Berg A.", "year": None, "title": "X"}) == "van_der_Berg_nd_X.pdf"
    assert pdf_filename({"authors": "Müller, Hans", "year": 2020, "title": "Y"}) == "Muller_2020_Y.pdf"


def test_match_by_filename(tmp_path: Path):
    p = tmp_path / "amj.2020.1234.pdf"
    p.write_bytes(b"not really a pdf")
    cands = [{"doi": "10.5465/other.1", "title": "x"}, {"doi": "10.5465/amj.2020.1234", "title": "y"}]
    assert match_article(p, cands) == cands[1]


def test_library_link():
    assert library_link("10.1/a b") == "https://warwick.summon.serialssolutions.com/#!/search?q=10.1%2Fa%20b"
    assert library_link(None) is None


def test_mendeley_body():
    assert _split_author("Teece D.J.") == {"first_name": "D.J.", "last_name": "Teece"}
    assert _split_author("Smith, John") == {"first_name": "John", "last_name": "Smith"}
    body = document_body({"title": "T", "authors": "Teece D.J.", "doi": "10.1/x", "year": 2020,
                          "journal": "AMJ", "ajg": "4*", "eid": "2-s2.0-1"},
                         {"abstract": "Abs", "authors": [{"first_name": "David", "last_name": "Teece"}]})
    assert body["abstract"] == "Abs" and body["authors"][0]["first_name"] == "David"
    assert body["identifiers"] == {"doi": "10.1/x", "scopus": "2-s2.0-1"}
    assert "AJG 4*" in body["tags"]


def test_open_url_endpoint(monkeypatch):
    from fastapi.testclient import TestClient

    from app import main

    opened = []
    monkeypatch.setattr(main, "_open_on_mac", lambda t, reveal=False: opened.append((t, reveal)))
    c = TestClient(main.app)
    assert c.post("/api/open-url", json={"url": "https://doi.org/10.1/x"}).status_code == 200
    assert c.post("/api/open-url", json={"url": "file:///etc/passwd"}).status_code == 400
    assert opened == [("https://doi.org/10.1/x", False)]


def test_save_env_and_reload(tmp_path, monkeypatch):
    from dotenv import dotenv_values

    from app import config

    env = tmp_path / ".env"
    env.write_text("# comment\nSCOPUS_API_KEY=old\nOTHER=keep\nSCOPUS_API_KEY=dup\n")
    monkeypatch.setattr(config, "ENV_FILE", env)
    config.save_env({"SCOPUS_API_KEY": "new123", "LIBRARY_DIR": "~/My Papers",
                     "LIBRARY_LINK_TEMPLATE": "https://x/#!/s?q={doi}"})
    text = env.read_text()
    assert text.startswith("# comment\nSCOPUS_API_KEY=new123\nOTHER=keep\n") and "dup" not in text
    vals = dotenv_values(env)
    assert vals["LIBRARY_DIR"] == "~/My Papers" and vals["LIBRARY_LINK_TEMPLATE"] == "https://x/#!/s?q={doi}"
    config.reload_settings()
    assert config.settings.scopus_api_key == "new123"
    assert config.settings.library_dir.name == "My Papers"
    import pytest
    with pytest.raises(ValueError):
        config.save_env({"PORT": "1"})


def test_config_endpoints(tmp_path, monkeypatch):
    from fastapi.testclient import TestClient

    from app import config, main

    env = tmp_path / ".env"
    env.write_text("MENDELEY_CLIENT_ID=1\nMENDELEY_CLIENT_SECRET=supersecret99\n")
    monkeypatch.setattr(config, "ENV_FILE", env)
    config.reload_settings()
    main.db.kv_set("mendeley_token", {"access_token": "x"})
    c = TestClient(main.app)
    cfg = {x["key"]: x for x in c.get("/api/config").json()}
    assert cfg["MENDELEY_CLIENT_SECRET"]["value"].endswith("et99") and "super" not in cfg["MENDELEY_CLIENT_SECRET"]["value"]
    # empty secret = unchanged; changing the client ID logs out of Mendeley
    r = c.post("/api/config", json={"values": {"MENDELEY_CLIENT_SECRET": "", "MENDELEY_CLIENT_ID": "2"}}).json()
    assert r["changed"] == ["MENDELEY_CLIENT_ID"] and main.db.kv_get("mendeley_token") is None
    r = c.post("/api/config", json={"clear": ["MENDELEY_CLIENT_SECRET"]}).json()
    assert config.settings.mendeley_client_secret == "" and r["status"]["mendeley_configured"] is False


def test_mendeley_offline_does_not_break_pdf_upload(tmp_path, monkeypatch):
    import httpx
    from fastapi.testclient import TestClient
    from pypdf import PdfWriter

    from app import main

    monkeypatch.setattr(main.settings, "library_dir", tmp_path / "lib")
    main.db.add_article({"eid": "2-s2.0-off", "doi": "10.1/off", "title": "Offline", "authors": "A B.", "year": 2020})
    main.db.kv_set("mendeley_token", {"access_token": "x", "expires_at": 9e12})

    def boom(*a, **k):
        raise httpx.ConnectError("offline")
    monkeypatch.setattr(main, "push_to_mendeley", boom)
    w = PdfWriter(); w.add_blank_page(10, 10)
    import io
    buf = io.BytesIO(); w.write(buf)
    r = TestClient(main.app).post("/api/library/2-s2.0-off/upload", files={"file": ("x.pdf", buf.getvalue(), "application/pdf")})
    assert r.status_code == 200 and "reach Mendeley" in r.json()["mendeley_error"]
    main.db.kv_del("mendeley_token")


def test_history_log_and_pdf(tmp_path):
    from pypdf import PdfReader

    from app import history
    from app.db import DB

    db = DB(tmp_path / "h.sqlite3")
    history.ensure_table(db)
    csv_path = tmp_path / "search_history.csv"
    history.log_search(db, csv_path, "dynamic capabilities", False, "TITLE-ABS-KEY(dynamic capabilities)",
                       {"year_from": 2018, "min_ajg": "3", "sort": "-citedby-count"}, 1777, 100, 7)
    history.log_search(db, csv_path, "absorptive & capacity <x>", True, "TITLE(absorptive)", {}, 50, 50, 50)
    rows = history.list_searches(db)
    assert [r["keywords"] for r in rows] == ["absorptive & capacity <x>", "dynamic capabilities"]
    assert rows[1]["filters_text"] == "Years 2018–…; AJG ≥ 3; sorted by most cited"
    assert csv_path.read_text().count("\n") == 3
    pdf = history.export_pdf(rows, tmp_path / "log.pdf",
                             [{"title": "T", "authors": "A B.", "journal": "AMJ", "ajg": "4*", "year": 2020, "cited_by": 5, "doi": "10.1/x"}])
    text = PdfReader(str(pdf)).pages[0].extract_text()
    assert "Literature search log" in text and "dynamic capabilities" in text and "Saved articles" in text
    history.delete_search(db, rows[0]["id"])
    assert len(history.list_searches(db)) == 1


def test_quality_levels_and_filter():
    from app.history import describe_filters
    from app.main import SearchRequest, passes_quality
    from app.rankings import quality_level

    assert quality_level("4*", None) == 5 and quality_level("3", "A") == 4 and quality_level(None, None) == 0
    assert quality_level("3", "A", "ajg") == 3 and quality_level("3", "A", "vhb") == 4
    req = SearchRequest(keywords="x", min_quality=4)
    assert passes_quality({"ajg": "4", "vhb": None}, req)
    assert passes_quality({"ajg": "2", "vhb": "A"}, req)          # VHB A counts as 4+
    assert not passes_quality({"ajg": "3", "vhb": "B"}, req)
    assert not passes_quality({"ajg": "2", "vhb": "A"}, SearchRequest(keywords="x", min_quality=4, quality_source="ajg"))
    assert passes_quality({"ajg": None, "vhb": None}, SearchRequest(keywords="x"))
    assert not passes_quality({"ajg": None, "vhb": None}, SearchRequest(keywords="x", min_quality=1))
    assert describe_filters({"min_quality": 4}) == "Journal quality 4+ (AJG 4 / VHB A or better)"
