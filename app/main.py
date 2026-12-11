"""DBA Research App: Scopus search -> Warwick Library -> local PDFs -> Mendeley / GoodNotes."""
from __future__ import annotations

import logging
import os
import subprocess
import sys
import threading
import webbrowser
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any

import httpx
from fastapi import FastAPI, File, HTTPException, UploadFile
from fastapi.responses import FileResponse, HTMLResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

from . import history, mendeley, pdfs, scopus
from . import mendeley_library as mlib
from .config import EDITABLE, ROOT, reload_settings, save_env, settings
from .db import DB
from .rankings import AJG_ORDER, LEVEL_LABEL, LEVEL_MEANING, VHB_ORDER, Rankings, meets, quality_level

log = logging.getLogger("dba")
db = DB(settings.db_path)
rankings = Rankings(settings.data_dir / "rankings")
history.ensure_table(db)
mlib.ensure_tables(db)
MENDELEY_CACHE = settings.data_dir / "mendeley-files"
HISTORY_CSV = settings.data_dir / "search_history.csv"
STATIC = Path(__file__).parent / "static"


# --- background watcher for the downloads folder ----------------------------

def process_pdf(article: dict, pdf: Path) -> dict:
    """After a PDF is stored: optional GoodNotes copy, upload to Mendeley if connected."""
    db.update(article["eid"], pdf_path=str(pdf), status="pdf")
    result: dict[str, Any] = {"pdf": str(pdf)}
    if settings.goodnotes_auto:
        db.update(article["eid"], goodnotes_path=str(pdfs.send_to_goodnotes(pdf)))
    if db.kv_get(mendeley.TOKEN_KEY):
        try:
            result["mendeley"] = push_to_mendeley(article["eid"])
        except mendeley.MendeleyError as exc:
            result["mendeley_error"] = str(exc)
        except httpx.HTTPError:
            result["mendeley_error"] = "Could not reach Mendeley (are you online?). Use 'Sync to Mendeley' later."
    return result


_scan_lock = threading.Lock()


def scan_once() -> list[str]:
    done = []
    with _scan_lock:  # the background watcher and the "Check Downloads" button share this
        for article, path in pdfs.scan_downloads(db.awaiting()):
            stored = pdfs.store_pdf(path, article)
            process_pdf(article, stored)
            done.append(article["eid"])
            log.info("Matched %s -> %s", path.name, stored.name)
    return done


def watcher(stop: threading.Event) -> None:
    while not stop.wait(4):
        try:
            if db.awaiting():
                scan_once()
        except Exception:  # noqa: BLE001 - keep the watcher alive
            log.exception("download scan failed")


@asynccontextmanager
async def lifespan(_app: FastAPI):
    stop = threading.Event()
    t = threading.Thread(target=watcher, args=(stop,), daemon=True)
    t.start()
    yield
    stop.set()


app = FastAPI(title="DBA Research App", lifespan=lifespan)
app.mount("/static", StaticFiles(directory=STATIC), name="static")


@app.get("/", response_class=HTMLResponse)
def index() -> FileResponse:
    return FileResponse(STATIC / "index.html")


# --- status -----------------------------------------------------------------

@app.get("/api/status")
def status() -> dict:
    connected = bool(db.kv_get(mendeley.TOKEN_KEY))
    return {
        "scopus": bool(settings.scopus_api_key),
        "scopus_insttoken": bool(settings.scopus_insttoken),
        "mendeley_configured": mendeley.configured(),
        "mendeley_connected": connected,
        "mendeley_redirect_uri": settings.mendeley_redirect_uri,
        "mendeley_folder": settings.mendeley_folder,
        "unpaywall": bool(settings.unpaywall_email),
        "rankings": rankings.status(),
        "library_dir": str(settings.library_dir),
        "downloads_dir": str(settings.downloads_dir),
        "goodnotes_dir": str(settings.goodnotes_dir),
        "goodnotes_auto": settings.goodnotes_auto,
        "ajg_levels": AJG_ORDER,
        "vhb_levels": VHB_ORDER,
        "quality_levels": [{"level": k, "label": LEVEL_LABEL[k], "meaning": LEVEL_MEANING[k]} for k in (1, 2, 3, 4, 5)],
    }


# --- settings editor ---------------------------------------------------------

def _mask(v: str) -> str:
    return "" if not v else ("•" * 6 + v[-4:] if len(v) > 6 else "•" * len(v))


@app.get("/api/config")
def get_config() -> list[dict]:
    out = []
    for key, (label, secret) in EDITABLE.items():
        val = os.getenv(key, "")
        effective = "" if secret else str(getattr(settings, key.lower(), "")).replace(str(Path.home()), "~")
        out.append({"key": key, "label": label, "secret": secret, "set": bool(val),
                    "value": _mask(val) if secret else val, "default": effective})
    return out


class ConfigUpdate(BaseModel):
    values: dict[str, str] = {}   # new values; secrets left empty mean "unchanged"
    clear: list[str] = []         # keys to empty


@app.post("/api/config")
def update_config(body: ConfigUpdate) -> dict:
    updates = {k: v.strip() for k, v in body.values.items()
               if not (EDITABLE.get(k, ("", False))[1] and not v.strip())}
    updates.update({k: "" for k in body.clear})
    if not updates:
        return {"changed": [], "status": status()}
    before = (settings.mendeley_client_id, settings.mendeley_client_secret)
    try:
        save_env(updates)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    reload_settings()
    if (settings.mendeley_client_id, settings.mendeley_client_secret) != before:
        mendeley.disconnect(db)  # old login belongs to the old Mendeley app
        mlib.clear(db)
    return {"changed": sorted(updates), "status": status()}


@app.post("/api/config/test-scopus")
def test_scopus() -> dict:
    try:
        res = scopus.search("TITLE(management)", max_results=1)
    except scopus.ScopusError as exc:
        return {"ok": False, "message": str(exc)}
    return {"ok": True, "message": f"Scopus key works ({res['total']:,} test results)."}


# --- search -----------------------------------------------------------------

class SearchRequest(BaseModel):
    keywords: str
    raw: bool = False
    year_from: int | None = None
    year_to: int | None = None
    subject_areas: list[str] = []
    doc_types: list[str] = ["ar", "re"]
    min_quality: int = 0            # 0 = any, 1..5 on the joint AJG/VHB scale (5 = 4* / A+)
    quality_source: str = "either"  # "either" | "ajg" | "vhb"
    min_ajg: str | None = None      # older filters, still understood
    min_vhb: str | None = None
    min_citations: int = 0
    ranked_only: bool = False
    max_results: int = 100
    sort: str = "-citedby-count"  # always most cited first
    with_metrics: bool = True


@app.post("/api/search")
def search(req: SearchRequest) -> dict:
    query = scopus.build_query(req.keywords, req.year_from, req.year_to,
                               req.subject_areas, req.doc_types, req.raw)
    try:
        res = scopus.search(query, max_results=min(req.max_results, 500), sort="-citedby-count")
    except scopus.ScopusError as exc:
        raise HTTPException(502, str(exc)) from exc

    saved = {a["eid"]: a for a in db.list()}
    results = []
    for a in res["results"]:
        a.update(rankings.rate(a))
        if a["cited_by"] < req.min_citations:
            continue
        a["quality"] = quality_level(a["ajg"], a["vhb"], "either")
        a["passes"] = passes_quality(a, req)
        a["library_link"] = pdfs.library_link(a["doi"])
        a["saved"] = a["eid"] in saved
        results.append(a)
    kept = [a for a in results if a["passes"]]

    if req.with_metrics:
        issns = sorted({a["issn"] or a["eissn"] for a in results if a["issn"] or a["eissn"]})
        with ThreadPoolExecutor(max_workers=3) as ex:
            metrics = dict(zip(issns, ex.map(lambda i: scopus.journal_metrics(i, db), issns)))
        for a in results:
            m = metrics.get(a["issn"] or a["eissn"]) or {}
            a["citescore"], a["sjr"], a["snip"] = m.get("citescore"), m.get("sjr"), m.get("snip")

    try:
        history.log_search(db, HISTORY_CSV, req.keywords, req.raw, query,
                           req.model_dump(exclude={"keywords", "raw", "with_metrics", "max_results", "doc_types"}),
                           res["total"], len(res["results"]), len(kept))
    except OSError:
        log.exception("could not write search history")
    results.sort(key=lambda a: a["cited_by"], reverse=True)
    # All fetched results come back with a "passes" flag, so the app can change the
    # journal-quality filter instantly without searching Scopus again.
    return {"query": query, "total": res["total"], "fetched": len(res["results"]),
            "kept": len(kept), "results": results}


def passes_quality(a: dict, req: SearchRequest) -> bool:
    if req.min_quality and quality_level(a["ajg"], a["vhb"], req.quality_source) < req.min_quality:
        return False
    # older AJG/VHB minimums: pass if either list meets its minimum
    if req.min_ajg or req.min_vhb:
        ok_ajg = bool(req.min_ajg) and meets(a["ajg"], req.min_ajg, AJG_ORDER)
        ok_vhb = bool(req.min_vhb) and meets(a["vhb"], req.min_vhb, VHB_ORDER)
        if not (ok_ajg or ok_vhb):
            return False
    if req.ranked_only and not (a["ajg"] or a["vhb"]):
        return False
    return True


# --- search history ---------------------------------------------------------

@app.get("/api/history")
def get_history() -> dict:
    return {"searches": history.list_searches(db), "csv": str(HISTORY_CSV)}


@app.delete("/api/history/{search_id}")
def delete_history(search_id: int) -> dict:
    history.delete_search(db, search_id)
    return {"ok": True}


class ExportRequest(BaseModel):
    include_articles: bool = True


@app.post("/api/history/export")
def export_history(req: ExportRequest) -> dict:
    out_dir = settings.library_dir / "Search logs"
    path = out_dir / f"Search log {time.strftime('%Y-%m-%d %H%M')}.pdf"
    history.export_pdf(history.list_searches(db), path, db.list() if req.include_articles else None)
    _open_on_mac(str(path))
    return {"path": str(path)}


@app.post("/api/history/reveal-csv")
def reveal_history_csv() -> dict:
    if not HISTORY_CSV.exists():
        raise HTTPException(404, "No searches logged yet.")
    _open_on_mac(str(HISTORY_CSV), reveal=True)
    return {"ok": True}


# --- library ----------------------------------------------------------------

def _enrich(a: dict) -> dict:
    a["library_link"] = pdfs.library_link(a.get("doi"))
    a.update(scopus.scopus_links(a.get("eid")))
    a["scholar_url"] = scopus.scholar_url(a.get("doi"), a.get("title"))
    a["pdf_exists"] = bool(a.get("pdf_path") and Path(a["pdf_path"]).exists())
    return a


@app.get("/api/library")
def library() -> list[dict]:
    items = [_enrich(a) for a in db.list()]
    return sorted(items, key=lambda a: a.get("cited_by") or 0, reverse=True)  # highest citations first


@app.post("/api/library")
def add_to_library(article: dict) -> dict:
    if not article.get("eid"):
        raise HTTPException(400, "eid missing")
    db.add_article(article)
    return _enrich(db.get(article["eid"]))


def _get(eid: str) -> dict:
    a = db.get(eid)
    if not a:
        raise HTTPException(404, "Article not in library")
    return a


@app.delete("/api/library/{eid}")
def remove(eid: str) -> dict:
    db.delete(eid)
    return {"ok": True}


@app.post("/api/library/{eid}/fetch")
def fetch_pdf(eid: str) -> dict:
    """Try an open-access copy first; otherwise mark as waiting for a browser download."""
    a = _get(eid)
    path = pdfs.download_open_access(a)
    if path:
        return {"source": "open_access", **process_pdf(a, path), "article": _enrich(db.get(eid))}
    db.update(eid, status="awaiting_pdf", awaiting_since=time.time())
    return {"source": "library", "library_link": pdfs.library_link(a.get("doi")), "article": _enrich(db.get(eid))}


@app.post("/api/library/{eid}/cancel-wait")
def cancel_wait(eid: str) -> dict:
    a = _get(eid)
    db.update(eid, status="pdf" if a.get("pdf_path") else "shortlisted")
    return _enrich(db.get(eid))


@app.post("/api/library/{eid}/upload")
async def upload_pdf(eid: str, file: UploadFile = File(...)) -> dict:
    a = _get(eid)
    tmp = settings.data_dir / f"upload_{int(time.time())}.pdf"
    tmp.write_bytes(await file.read())
    if not pdfs.is_pdf(tmp):
        tmp.unlink(missing_ok=True)
        raise HTTPException(400, "That file is not a PDF.")
    stored = pdfs.store_pdf(tmp, a)
    return {**process_pdf(a, stored), "article": _enrich(db.get(eid))}


@app.get("/api/library/{eid}/pdf")
def get_pdf(eid: str) -> FileResponse:
    a = _get(eid)
    if not a.get("pdf_path") or not Path(a["pdf_path"]).exists():
        raise HTTPException(404, "No PDF stored")
    return FileResponse(a["pdf_path"], media_type="application/pdf")


def _open_on_mac(target: str, reveal: bool = False) -> None:
    """Open a URL or file with the Mac's default app (browser, Preview, Finder)."""
    if sys.platform == "darwin":
        subprocess.Popen(["open", "-R", target] if reveal else ["open", target])
    else:
        webbrowser.open(target if "://" in target else Path(target).as_uri())


class OpenUrl(BaseModel):
    url: str


@app.post("/api/open-url")
def open_url(body: OpenUrl) -> dict:
    """Links open in the real browser, where the Warwick / publisher logins live."""
    if not body.url.startswith(("https://", "http://")):
        raise HTTPException(400, "Only web links can be opened.")
    _open_on_mac(body.url)
    return {"ok": True}


@app.post("/api/library/{eid}/open-pdf")
def open_pdf(eid: str, reveal: bool = False) -> dict:
    a = _get(eid)
    if not a.get("pdf_path") or not Path(a["pdf_path"]).exists():
        raise HTTPException(404, "No PDF stored")
    _open_on_mac(a["pdf_path"], reveal=reveal)
    return {"ok": True}


@app.post("/api/scan")
def scan() -> dict:
    return {"matched": scan_once()}


def push_to_mendeley(eid: str) -> dict:
    a = db.get(eid)
    client = mendeley.Client(db)
    doc_id = a.get("mendeley_id")
    if not doc_id:
        doc = client.create_document(a)
        doc_id = doc["id"]
        db.update(eid, mendeley_id=doc_id)
        if settings.mendeley_folder:
            client.add_to_folder(client.folder_id(settings.mendeley_folder), doc_id)
    file_uploaded = False
    if a.get("pdf_path") and Path(a["pdf_path"]).exists() and not db.kv_get(f"mendeley_file:{eid}"):
        client.attach_file(doc_id, Path(a["pdf_path"]))
        db.kv_set(f"mendeley_file:{eid}", True)
        file_uploaded = True
    return {"document_id": doc_id, "file_uploaded": file_uploaded}


@app.post("/api/library/{eid}/mendeley")
def to_mendeley(eid: str) -> dict:
    _get(eid)
    try:
        res = push_to_mendeley(eid)
    except mendeley.NotConnected as exc:
        raise HTTPException(401, str(exc)) from exc
    except mendeley.MendeleyError as exc:
        raise HTTPException(502, str(exc)) from exc
    except httpx.HTTPError as exc:
        raise HTTPException(502, "Could not reach Mendeley (are you online?).") from exc
    return {**res, "article": _enrich(db.get(eid))}


@app.post("/api/library/{eid}/goodnotes")
def to_goodnotes(eid: str) -> dict:
    a = _get(eid)
    if not a.get("pdf_path") or not Path(a["pdf_path"]).exists():
        raise HTTPException(400, "Store the PDF first.")
    dest = pdfs.send_to_goodnotes(Path(a["pdf_path"]))
    db.update(eid, goodnotes_path=str(dest))
    return {"path": str(dest), "article": _enrich(db.get(eid))}


class NotesBody(BaseModel):
    notes: str


@app.post("/api/library/{eid}/notes")
def save_notes(eid: str, body: NotesBody) -> dict:
    _get(eid)
    db.update(eid, notes=body.notes)
    return _enrich(db.get(eid))


# --- Mendeley library (read-only) ---------------------------------------------

def _mendeley_call(fn):
    """Run a Mendeley request and turn its failures into messages for the app."""
    try:
        return fn()
    except mendeley.NotConnected as exc:
        raise HTTPException(401, str(exc)) from exc
    except mendeley.MendeleyError as exc:
        raise HTTPException(502, str(exc)) from exc
    except httpx.HTTPError as exc:
        raise HTTPException(502, "Could not reach Mendeley (are you online?).") from exc


@app.post("/api/mendeley/sync")
def mendeley_sync() -> dict:
    return _mendeley_call(lambda: mlib.sync(db, mlib.LibraryClient(db)))


@app.get("/api/mendeley/library")
def mendeley_library(folder: str | None = None) -> dict:
    in_dba = {a["mendeley_id"]: a["eid"] for a in db.list() if a.get("mendeley_id")}
    papers = []
    for p in mlib.list_documents(db, folder):
        doc = p.pop("doc")
        ids = doc.get("identifiers") or {}
        p.update(rankings.rate({"issn": ids.get("issn"), "eissn": ids.get("eissn"), "journal": doc.get("source")}))
        p["quality"] = quality_level(p["ajg"], p["vhb"])
        p.update(abstract=doc.get("abstract"), doi=ids.get("doi"), tags=doc.get("tags") or [],
                 type=doc.get("type"), in_dba=in_dba.get(p["id"]))
        for f in p["files"]:
            f["cached"] = mlib.cache_path(MENDELEY_CACHE, f).exists()
        papers.append(p)
    return {"synced_at": db.kv_get(mlib.LAST_SYNC_KEY), "folders": mlib.folder_tree(db), "papers": papers}


def _mendeley_pdf(file_id: str) -> Path:
    if not mlib.get_file(db, file_id):
        raise HTTPException(404, "This PDF is not in the Mendeley library (sync again?).")
    return _mendeley_call(lambda: mlib.ensure_pdf(db, mlib.LibraryClient(db), MENDELEY_CACHE, file_id))


@app.get("/api/mendeley/files/{file_id}/pdf")
def mendeley_pdf(file_id: str) -> FileResponse:
    return FileResponse(_mendeley_pdf(file_id), media_type="application/pdf")


@app.post("/api/mendeley/files/{file_id}/open")
def mendeley_open_pdf(file_id: str, reveal: bool = False) -> dict:
    _open_on_mac(str(_mendeley_pdf(file_id)), reveal=reveal)
    return {"ok": True}


# --- rankings ---------------------------------------------------------------

@app.post("/api/rankings/upload")
async def upload_ranking(kind: str, file: UploadFile = File(...)) -> dict:
    if kind not in ("ajg", "vhb"):
        raise HTTPException(400, "kind must be ajg or vhb")
    name = f"{kind}_{Path(file.filename or 'list').stem}.csv"
    (rankings.folder / name).write_bytes(await file.read())
    rankings.reload()
    return rankings.status()


@app.post("/api/rankings/reload")
def reload_rankings() -> dict:
    rankings.reload()
    return rankings.status()


# --- Mendeley login -----------------------------------------------------------

@app.get("/auth/mendeley")
def mendeley_login() -> RedirectResponse:
    try:
        return RedirectResponse(mendeley.authorize_url(db))
    except mendeley.MendeleyError as exc:
        raise HTTPException(400, str(exc)) from exc


@app.get("/auth/mendeley/callback")
def mendeley_callback(code: str = "", state: str = "", error: str = "") -> RedirectResponse:
    if error or not code:
        return RedirectResponse(f"/?mendeley=error&msg={error or 'no_code'}")
    try:
        mendeley.handle_callback(db, code, state)
    except mendeley.MendeleyError:
        return RedirectResponse("/?mendeley=error")
    return RedirectResponse("/?mendeley=connected")


@app.post("/auth/mendeley/logout")
def mendeley_logout() -> dict:
    mendeley.disconnect(db)
    mlib.clear(db)  # the local copy belongs to the account that signed out
    return {"ok": True}


def run() -> None:
    import uvicorn

    url = f"http://localhost:{settings.port}"
    threading.Timer(1.5, lambda: webbrowser.open(url)).start()
    uvicorn.run(app, host="127.0.0.1", port=settings.port)


if __name__ == "__main__":
    run()
