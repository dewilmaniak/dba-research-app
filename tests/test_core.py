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
    assert a["open_access"] is True and a["scopus_url"] == "https://scopus/x"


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
