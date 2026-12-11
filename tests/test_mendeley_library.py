import hashlib
import json

import httpx
import pytest

from app import mendeley
from app import mendeley_library as mlib
from app.db import DB

PDF = b"%PDF-1.4 test pdf"
HASH = hashlib.sha1(PDF).hexdigest()


def fake_mendeley(seen: list[httpx.Request]):
    """A tiny Mendeley: 3 papers (paged 2 + 1), nested folders, one PDF behind an S3 redirect."""
    docs = [
        {"id": "d1", "title": "Dynamic capabilities", "year": 2007, "source": "Strategic Management Journal",
         "identifiers": {"issn": "0143-2095", "doi": "10.1/d1"}, "authors": [{"first_name": "D.", "last_name": "Teece"}],
         "created": "2026-01-01T00:00:00Z", "read": True, "starred": False, "tags": ["core"]},
        {"id": "d2", "title": "Absorptive capacity", "year": 1990, "source": "ASQ",
         "authors": [{"last_name": n} for n in ("Cohen", "Levinthal", "X", "Y")], "created": "2026-02-01T00:00:00Z"},
        {"id": "d3", "title": "Unfiled", "created": "2026-03-01T00:00:00Z"},
    ]
    folders = [{"id": "f-top", "name": "Thesis"}, {"id": "f-sub", "name": "Chapter 2", "parent_id": "f-top"}]
    members = {"f-top": ["d1"], "f-sub": ["d1", "d2"]}
    files = [{"id": "file1", "document_id": "d1", "file_name": "teece.pdf", "filehash": HASH, "size": len(PDF),
              "created": "2026-01-01T00:00:00Z"}]

    def handler(req: httpx.Request) -> httpx.Response:
        seen.append(req)
        if req.url.host == "s3.example.com":
            return httpx.Response(200, content=PDF)
        path = req.url.path
        if path == "/documents":
            if req.url.params.get("page") == "2":
                return httpx.Response(200, json=docs[2:])
            nxt = 'https://api.mendeley.com/documents?page=2&limit=500&view=all'
            return httpx.Response(200, json=docs[:2], headers={"Link": f'<{nxt}>; rel="next"'})
        if path == "/folders":
            return httpx.Response(200, json=folders)
        if path.startswith("/folders/"):
            return httpx.Response(200, json=[{"id": d} for d in members[path.split("/")[2]]])
        if path == "/files":
            return httpx.Response(200, json=files)
        if path == "/files/file1":
            return httpx.Response(303, headers={"Location": "https://s3.example.com/bucket/file1?sig=abc"})
        return httpx.Response(404)

    return httpx.MockTransport(handler)


@pytest.fixture
def lib(tmp_path):
    db = DB(tmp_path / "t.sqlite3")
    mlib.ensure_tables(db)
    db.kv_set(mendeley.TOKEN_KEY, {"access_token": "secret-token", "expires_at": 9e12})
    seen: list[httpx.Request] = []
    client = mlib.LibraryClient(db, transport=fake_mendeley(seen))
    return db, client, seen


def test_sync_follows_pages_and_counts_subfolders(lib):
    db, client, seen = lib
    assert mlib.sync(db, client) == {"documents": 3, "folders": 2, "files": 1}
    assert all(r.headers["user-agent"].startswith("DBA-Research/") for r in seen)
    tree = mlib.folder_tree(db)
    assert [(f["name"], f["count"]) for f in tree] == [("Thesis", 2)]          # d1 counted once
    assert [(f["name"], f["count"]) for f in tree[0]["children"]] == [("Chapter 2", 2)]
    papers = mlib.list_documents(db)
    assert [p["id"] for p in papers] == ["d3", "d2", "d1"]                    # newest added first
    assert papers[1]["authors"] == "Cohen et al." and papers[2]["authors"] == "Teece"
    assert papers[2]["read"] == 1 and papers[2]["files"][0]["filehash"] == HASH
    assert {p["id"] for p in mlib.list_documents(db, "f-top")} == {"d1", "d2"}  # includes subfolder


def test_sync_replaces_old_copy_and_clear(lib):
    db, client, _ = lib
    mlib.sync(db, client)
    with db.conn() as c:
        c.execute("INSERT INTO m_documents (id, data) VALUES ('gone', '{}')")
    mlib.sync(db, client)
    assert "gone" not in {p["id"] for p in mlib.list_documents(db)}
    mlib.clear(db)
    assert mlib.list_documents(db) == [] and db.kv_get(mlib.LAST_SYNC_KEY) is None


def test_pdf_download_drops_token_on_storage_redirect(lib, tmp_path):
    db, client, seen = lib
    mlib.sync(db, client)
    path = mlib.ensure_pdf(db, client, tmp_path / "cache", "file1")
    assert path.read_bytes() == PDF and path.name == f"{HASH}.pdf"
    api_call, s3_call = seen[-2], seen[-1]
    assert api_call.headers["authorization"] == "Bearer secret-token"
    assert s3_call.url.host == "s3.example.com" and "authorization" not in s3_call.headers
    n = len(seen)
    mlib.ensure_pdf(db, client, tmp_path / "cache", "file1")              # cached: no new request
    assert len(seen) == n


def test_truncated_pdf_is_rejected(lib, tmp_path):
    db, client, _ = lib
    mlib.sync(db, client)
    with db.conn() as c:
        c.execute("UPDATE m_files SET size = 99999")
    with pytest.raises(mendeley.MendeleyError):
        mlib.ensure_pdf(db, client, tmp_path / "cache", "file1")
    assert not list((tmp_path / "cache").glob("*.pdf"))


def test_library_endpoint_adds_rankings(monkeypatch):
    from fastapi.testclient import TestClient

    from app import main

    with main.db.conn() as c:
        c.execute("DELETE FROM m_documents")
        c.execute("INSERT INTO m_documents (id, data, title, created) VALUES (?, ?, ?, ?)",
                  ("d9", json.dumps({"id": "d9", "source": "AMJ", "identifiers": {"issn": "0001-4273", "doi": "10.1/x"}}),
                   "T", "2026"))
    monkeypatch.setattr(main.rankings, "rate", lambda a: {"ajg": "4*" if a["issn"] == "0001-4273" else None, "vhb": None})
    r = TestClient(main.app).get("/api/mendeley/library").json()
    p = r["papers"][0]
    assert (p["ajg"], p["quality"], p["doi"], p["files"]) == ("4*", 5, "10.1/x", [])
    mlib.clear(main.db)


def test_signing_out_clears_the_local_copy():
    from fastapi.testclient import TestClient

    from app import main

    with main.db.conn() as c:
        c.execute("INSERT OR REPLACE INTO m_documents (id, data) VALUES ('d1', '{}')")
    TestClient(main.app).post("/auth/mendeley/logout")
    assert mlib.list_documents(main.db) == []


def test_unwrap_pdf_from_form_envelope():
    wrapped = (b"--Abc123\r\nContent-Disposition: form-data; name=\"file\"\r\n"
               b"Content-Type: application/octet-stream\r\n\r\n" + PDF + b"\r\n--Abc123--\r\n")
    assert mlib.unwrap_pdf(wrapped) == PDF
    assert mlib.unwrap_pdf(PDF) == PDF
