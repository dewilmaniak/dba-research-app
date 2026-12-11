"""Read the user's own Mendeley library: papers, folders and PDFs (read-only).

Sync is a full fetch each time (personal libraries are small), stored in SQLite so the
Mendeley tab works without waiting for the network. PDFs are downloaded on demand into
``data/mendeley-files/<filehash>.pdf``.

API facts learned in the M2 tablet app and reused here:
- every request carries a User-Agent, otherwise Cloudflare in front of Mendeley blocks it;
- ``GET /files/{id}`` redirects to a storage link that must be fetched *without* the
  Mendeley bearer token;
- ``filehash`` is Mendeley's own id for the file content (not a plain SHA-1 of what is served);
- some uploaders store a PDF wrapped in a multipart form envelope, which is unwrapped here;
- trashed papers are only listed under ``/trash``, not in ``/documents``.
"""
from __future__ import annotations

import json
import time
from pathlib import Path
from typing import Any, Iterator

import httpx

from . import mendeley
from .db import DB

USER_AGENT = "DBA-Research/1.0 (+https://github.com/dewilmaniak/dba-research-app)"
DOC_TYPE = "application/vnd.mendeley-document.1+json"
FOLDER_TYPE = "application/vnd.mendeley-folder.1+json"
FILE_TYPE = "application/vnd.mendeley-file.1+json"
PAGE = 500  # Mendeley's maximum page size for documents, folders and files
LAST_SYNC_KEY = "mendeley_library_synced_at"

SCHEMA = """
CREATE TABLE IF NOT EXISTS m_documents (
    id TEXT PRIMARY KEY,
    data TEXT NOT NULL,          -- Mendeley's own JSON for the paper
    title TEXT,
    year INTEGER,
    source TEXT,
    authors TEXT,
    created TEXT,
    last_modified TEXT,
    read INTEGER,
    starred INTEGER
);
CREATE TABLE IF NOT EXISTS m_folders (
    id TEXT PRIMARY KEY,
    name TEXT,
    parent_id TEXT
);
CREATE TABLE IF NOT EXISTS m_folder_docs (
    folder_id TEXT,
    document_id TEXT,
    PRIMARY KEY (folder_id, document_id)
);
CREATE TABLE IF NOT EXISTS m_files (
    id TEXT PRIMARY KEY,
    document_id TEXT,
    file_name TEXT,
    filehash TEXT,
    size INTEGER,
    created TEXT
);
CREATE INDEX IF NOT EXISTS idx_m_files_doc ON m_files(document_id);
"""


def ensure_tables(db: DB) -> None:
    with db.conn() as c:
        c.executescript(SCHEMA)


def clear(db: DB) -> None:
    """Forget the local copy (after signing out). Cached PDFs are named by hash and stay."""
    with db.conn() as c:
        for table in ("m_documents", "m_folders", "m_folder_docs", "m_files"):
            c.execute(f"DELETE FROM {table}")
    db.kv_del(LAST_SYNC_KEY)


# --- talking to Mendeley -----------------------------------------------------

class LibraryClient:
    """Read-only access to the signed-in user's library."""

    def __init__(self, db: DB, transport: httpx.BaseTransport | None = None):
        self.db = db
        self.http = httpx.Client(base_url=mendeley.API, timeout=60, transport=transport,
                                 headers={"User-Agent": USER_AGENT})
        # storage links (S3) are fetched by a client that never carries the Mendeley token
        self.storage = httpx.Client(timeout=120, transport=transport, follow_redirects=True,
                                    headers={"User-Agent": USER_AGENT})

    def _auth(self, accept: str) -> dict[str, str]:
        return {"Authorization": f"Bearer {mendeley.access_token(self.db)}", "Accept": accept}

    def _check(self, r: httpx.Response) -> httpx.Response:
        if r.status_code == 401:
            raise mendeley.NotConnected("Mendeley rejected the login. Please sign in again.")
        if r.status_code >= 400:
            raise mendeley.MendeleyError(f"Mendeley error {r.status_code}: {r.text[:300]}")
        return r

    def pages(self, path: str, accept: str, **params: Any) -> Iterator[dict]:
        """Every item of a list endpoint, following the ``Link: rel=next`` header."""
        url: str | None = path
        query: dict[str, Any] | None = {"limit": PAGE, **params}
        while url:
            r = self._check(self.http.get(url, params=query, headers=self._auth(accept)))
            yield from r.json()
            url = r.links.get("next", {}).get("url")
            query = None  # the next link already carries all parameters

    def documents(self) -> list[dict]:
        return list(self.pages("/documents", DOC_TYPE, view="all"))

    def folders(self) -> list[dict]:
        return list(self.pages("/folders", FOLDER_TYPE))

    def folder_document_ids(self, folder_id: str) -> list[str]:
        return [d["id"] for d in self.pages(f"/folders/{folder_id}/documents", DOC_TYPE)]

    def files(self) -> list[dict]:
        return list(self.pages("/files", FILE_TYPE))

    def download_file(self, file_id: str, dest: Path, size: int | None = None) -> Path:
        r = self.http.get(f"/files/{file_id}", headers=self._auth("application/pdf"))
        if r.status_code in (301, 302, 303, 307, 308):
            r = self.storage.get(r.headers["location"])  # no bearer token on the storage link
        self._check(r)
        data = r.content
        if size and len(data) != size:
            raise mendeley.MendeleyError("The PDF from Mendeley arrived incomplete. Please try again.")
        data = unwrap_pdf(data)
        if not data.startswith(b"%PDF-"):
            raise mendeley.MendeleyError("The file stored in Mendeley is not a readable PDF.")
        dest.parent.mkdir(parents=True, exist_ok=True)
        tmp = dest.with_suffix(".part")
        tmp.write_bytes(data)
        tmp.replace(dest)
        return dest


def unwrap_pdf(data: bytes) -> bytes:
    """Return the PDF inside a multipart form envelope, or ``data`` unchanged.

    Some uploaders send a PDF to Mendeley as a form upload instead of the raw file, and
    Mendeley then stores the whole envelope (``--boundary``, part headers, PDF, ``--boundary--``).
    """
    if not data.startswith(b"--"):
        return data
    boundary = data.split(b"\r\n", 1)[0]
    start = data.find(b"\r\n\r\n")
    end = data.rfind(b"\r\n" + boundary + b"--")
    if start < 0 or end <= start:
        return data
    return data[start + 4:end]


# --- sync into SQLite --------------------------------------------------------

def _authors_text(doc: dict) -> str:
    names = [a.get("last_name") or a.get("first_name") or "" for a in doc.get("authors") or []]
    names = [n for n in names if n]
    if len(names) > 3:
        return f"{names[0]} et al."
    return ", ".join(names)


def sync(db: DB, client: LibraryClient) -> dict:
    """Fetch the whole library and replace the local copy in one transaction."""
    docs = client.documents()
    folders = client.folders()
    memberships = [(f["id"], doc_id) for f in folders for doc_id in client.folder_document_ids(f["id"])]
    files = client.files()
    with db.conn() as c:
        c.execute("DELETE FROM m_documents")
        c.execute("DELETE FROM m_folders")
        c.execute("DELETE FROM m_folder_docs")
        c.execute("DELETE FROM m_files")
        c.executemany(
            "INSERT INTO m_documents VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            [(d["id"], json.dumps(d), d.get("title"), d.get("year"), d.get("source"), _authors_text(d),
              d.get("created"), d.get("last_modified"), int(bool(d.get("read"))), int(bool(d.get("starred"))))
             for d in docs],
        )
        c.executemany("INSERT INTO m_folders VALUES (?, ?, ?)",
                      [(f["id"], f.get("name"), f.get("parent_id")) for f in folders])
        c.executemany("INSERT OR IGNORE INTO m_folder_docs VALUES (?, ?)", memberships)
        c.executemany(
            "INSERT INTO m_files VALUES (?, ?, ?, ?, ?, ?)",
            [(f["id"], f.get("document_id"), f.get("file_name"), f.get("filehash"), f.get("size"), f.get("created"))
             for f in files],
        )
    db.kv_set(LAST_SYNC_KEY, time.time())
    return {"documents": len(docs), "folders": len(folders), "files": len(files)}


# --- reading the local copy ----------------------------------------------------

def folder_tree(db: DB) -> list[dict]:
    """Folders with paper counts that include all subfolders (each paper counted once)."""
    with db.conn() as c:
        folders = [dict(r) for r in c.execute("SELECT * FROM m_folders ORDER BY name COLLATE NOCASE")]
        members: dict[str, set[str]] = {}
        for r in c.execute("SELECT folder_id, document_id FROM m_folder_docs"):
            members.setdefault(r["folder_id"], set()).add(r["document_id"])
    children: dict[str | None, list[dict]] = {}
    ids = {f["id"] for f in folders}
    for f in folders:
        parent = f["parent_id"] if f["parent_id"] in ids else None
        children.setdefault(parent, []).append(f)

    def build(f: dict, seen: set[str]) -> tuple[dict, set[str]]:
        papers = set(members.get(f["id"], set()))
        kids = []
        for child in children.get(f["id"], []):
            if child["id"] in seen:  # guard against a broken parent loop
                continue
            node, sub = build(child, seen | {child["id"]})
            kids.append(node)
            papers |= sub
        return {"id": f["id"], "name": f["name"], "count": len(papers), "children": kids}, papers

    return [build(f, {f["id"]})[0] for f in children.get(None, [])]


def _descendants(db: DB, folder_id: str) -> set[str]:
    with db.conn() as c:
        rows = [(r["id"], r["parent_id"]) for r in c.execute("SELECT id, parent_id FROM m_folders")]
    found, frontier = {folder_id}, [folder_id]
    while frontier:
        current = frontier.pop()
        for fid, parent in rows:
            if parent == current and fid not in found:
                found.add(fid)
                frontier.append(fid)
    return found


def list_documents(db: DB, folder_id: str | None = None) -> list[dict]:
    """Papers for the list view, newest first. ``folder_id`` includes its subfolders."""
    sql = "SELECT d.* FROM m_documents d"
    args: list[Any] = []
    if folder_id:
        ids = sorted(_descendants(db, folder_id))
        sql += (f" WHERE d.id IN (SELECT document_id FROM m_folder_docs WHERE folder_id IN "
                f"({','.join('?' * len(ids))}))")
        args = ids
    sql += " ORDER BY d.created DESC"
    with db.conn() as c:
        rows = [dict(r) for r in c.execute(sql, args)]
        files: dict[str, list[dict]] = {}
        for r in c.execute("SELECT * FROM m_files ORDER BY created"):
            files.setdefault(r["document_id"], []).append(dict(r))
    out = []
    for r in rows:
        doc = json.loads(r.pop("data"))
        out.append({**r, "doc": doc, "files": files.get(r["id"], [])})
    return out


def get_file(db: DB, file_id: str) -> dict | None:
    with db.conn() as c:
        r = c.execute("SELECT * FROM m_files WHERE id = ?", (file_id,)).fetchone()
    return dict(r) if r else None


def cache_path(cache_dir: Path, f: dict) -> Path:
    return cache_dir / f"{f.get('filehash') or f['id']}.pdf"


def ensure_pdf(db: DB, client: LibraryClient, cache_dir: Path, file_id: str) -> Path:
    """Local path of a Mendeley PDF, downloading it the first time."""
    f = get_file(db, file_id)
    if not f:
        raise KeyError(file_id)
    path = cache_path(cache_dir, f)
    if not path.exists():
        client.download_file(file_id, path, f.get("size"))
    return path
