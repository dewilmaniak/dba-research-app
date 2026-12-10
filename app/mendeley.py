"""Mendeley API: OAuth2 login, create documents, attach PDFs, file into a folder.

Docs: https://dev.mendeley.com/  (register an app at https://dev.mendeley.com/myapps.html
with redirect URL http://localhost:<PORT>/auth/mendeley/callback)
"""
from __future__ import annotations

import secrets
import time
from pathlib import Path
from typing import Any
from urllib.parse import urlencode

import httpx

from .config import settings
from .db import DB

API = "https://api.mendeley.com"
DOC_TYPE = "application/vnd.mendeley-document.1+json"
FOLDER_TYPE = "application/vnd.mendeley-folder.1+json"
TOKEN_KEY = "mendeley_token"


class MendeleyError(RuntimeError):
    pass


class NotConnected(MendeleyError):
    pass


def configured() -> bool:
    return bool(settings.mendeley_client_id and settings.mendeley_client_secret)


def authorize_url(db: DB) -> str:
    if not configured():
        raise MendeleyError("MENDELEY_CLIENT_ID / MENDELEY_CLIENT_SECRET are not set in .env")
    state = secrets.token_urlsafe(16)
    db.kv_set("mendeley_state", state)
    return f"{API}/oauth/authorize?" + urlencode({
        "client_id": settings.mendeley_client_id,
        "redirect_uri": settings.mendeley_redirect_uri,
        "response_type": "code",
        "scope": "all",
        "state": state,
    })


def _token_request(data: dict[str, str]) -> dict[str, Any]:
    r = httpx.post(
        f"{API}/oauth/token",
        data=data,
        auth=(settings.mendeley_client_id, settings.mendeley_client_secret),
        timeout=30,
    )
    if r.status_code != 200:
        raise MendeleyError(f"Mendeley token request failed ({r.status_code}): {r.text[:200]}")
    tok = r.json()
    tok["expires_at"] = time.time() + int(tok.get("expires_in", 3600)) - 60
    return tok


def handle_callback(db: DB, code: str, state: str) -> None:
    if state != db.kv_get("mendeley_state"):
        raise MendeleyError("Login state mismatch. Please try connecting again.")
    tok = _token_request({
        "grant_type": "authorization_code",
        "code": code,
        "redirect_uri": settings.mendeley_redirect_uri,
    })
    db.kv_set(TOKEN_KEY, tok)
    db.kv_del("mendeley_state")


def access_token(db: DB) -> str:
    tok = db.kv_get(TOKEN_KEY)
    if not tok:
        raise NotConnected("Mendeley is not connected.")
    if time.time() >= tok.get("expires_at", 0):
        if not tok.get("refresh_token"):
            raise NotConnected("Mendeley login expired.")
        try:
            new = _token_request({
                "grant_type": "refresh_token",
                "refresh_token": tok["refresh_token"],
                "redirect_uri": settings.mendeley_redirect_uri,
            })
        except MendeleyError as exc:
            db.kv_del(TOKEN_KEY)
            raise NotConnected("Mendeley login expired. Please connect again.") from exc
        new.setdefault("refresh_token", tok["refresh_token"])
        db.kv_set(TOKEN_KEY, new)
        tok = new
    return tok["access_token"]


def disconnect(db: DB) -> None:
    db.kv_del(TOKEN_KEY)


class Client:
    def __init__(self, db: DB):
        self.db = db
        self.http = httpx.Client(base_url=API, timeout=60)

    def _h(self, **extra: str) -> dict[str, str]:
        return {"Authorization": f"Bearer {access_token(self.db)}", **extra}

    def _check(self, r: httpx.Response) -> httpx.Response:
        if r.status_code == 401:
            raise NotConnected("Mendeley rejected the login. Please connect again.")
        if r.status_code >= 400:
            raise MendeleyError(f"Mendeley error {r.status_code}: {r.text[:300]}")
        return r

    def profile(self) -> dict:
        return self._check(self.http.get("/profiles/me", headers=self._h(Accept="application/vnd.mendeley-profiles.1+json"))).json()

    def catalog_by_doi(self, doi: str) -> dict | None:
        r = self.http.get("/catalog", params={"doi": doi, "view": "bib"}, headers=self._h(Accept=DOC_TYPE))
        if r.status_code != 200:
            return None
        items = r.json()
        return items[0] if items else None

    def create_document(self, article: dict) -> dict:
        body = document_body(article, self.catalog_by_doi(article["doi"]) if article.get("doi") else None)
        r = self.http.post("/documents", json=body, headers=self._h(**{"Content-Type": DOC_TYPE, "Accept": DOC_TYPE}))
        return self._check(r).json()

    def attach_file(self, document_id: str, pdf: Path) -> dict:
        headers = self._h(**{
            "Content-Type": "application/pdf",
            "Content-Disposition": f'attachment; filename="{pdf.name}"',
            "Link": f'<{API}/documents/{document_id}>; rel="document"',
        })
        r = self.http.post("/files", content=pdf.read_bytes(), headers=headers)
        return self._check(r).json()

    def folder_id(self, name: str) -> str:
        r = self._check(self.http.get("/folders", params={"limit": 500}, headers=self._h(Accept=FOLDER_TYPE)))
        for f in r.json():
            if f.get("name") == name:
                return f["id"]
        r = self.http.post("/folders", json={"name": name}, headers=self._h(**{"Content-Type": FOLDER_TYPE, "Accept": FOLDER_TYPE}))
        return self._check(r).json()["id"]

    def add_to_folder(self, folder_id: str, document_id: str) -> None:
        r = self.http.post(f"/folders/{folder_id}/documents", json={"id": document_id}, headers=self._h(**{"Content-Type": DOC_TYPE}))
        self._check(r)


def _split_author(name: str) -> dict[str, str]:
    name = name.strip()
    if "," in name:
        last, first = [p.strip() for p in name.split(",", 1)]
    else:
        parts = name.split()
        # Scopus style "Smith J." -> last name first
        initials = [p for p in parts if p.endswith(".")]
        last = " ".join(p for p in parts if p not in initials) or parts[0]
        first = " ".join(initials)
    return {"first_name": first, "last_name": last}


def document_body(article: dict, catalog: dict | None) -> dict:
    """Build the Mendeley document; prefer the richer Mendeley catalog record if found."""
    authors = article.get("authors") or ""
    if isinstance(authors, str):
        authors = [a for a in authors.split(";") if a.strip()]
    body: dict[str, Any] = {
        "type": "journal",
        "title": article.get("title") or "Untitled",
        "source": article.get("journal"),
        "year": article.get("year"),
        "authors": [_split_author(a) for a in authors],
        "identifiers": {k: v for k, v in {
            "doi": article.get("doi"),
            "scopus": article.get("eid"),
            "issn": article.get("issn"),
        }.items() if v},
        "tags": [t for t in (
            f"AJG {article['ajg']}" if article.get("ajg") else None,
            f"VHB {article['vhb']}" if article.get("vhb") else None,
            "dba-research-app",
        ) if t],
    }
    if catalog:
        for key in ("title", "source", "year", "authors", "abstract", "volume", "issue", "pages", "keywords"):
            if catalog.get(key):
                body[key] = catalog[key]
    return {k: v for k, v in body.items() if v not in (None, [], {})}
