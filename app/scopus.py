"""Scopus Search API and Serial Title API (journal metrics)."""
from __future__ import annotations

import time
from typing import Any

import httpx

from .config import settings
from .db import DB

BASE = "https://api.elsevier.com/content"


class ScopusError(RuntimeError):
    pass


def _headers() -> dict[str, str]:
    if not settings.scopus_api_key:
        raise ScopusError("SCOPUS_API_KEY is not set. Add it to your .env file.")
    h = {"X-ELS-APIKey": settings.scopus_api_key, "Accept": "application/json"}
    if settings.scopus_insttoken:
        h["X-ELS-Insttoken"] = settings.scopus_insttoken
    return h


def build_query(
    keywords: str,
    year_from: int | None = None,
    year_to: int | None = None,
    subject_areas: list[str] | None = None,
    doc_types: list[str] | None = None,
    raw: bool = False,
) -> str:
    """Build a Scopus advanced-search query string.

    If ``raw`` is true, ``keywords`` is used as a full Scopus query as-is.
    """
    parts = [keywords.strip() if raw else f"TITLE-ABS-KEY({keywords.strip()})"]
    if year_from:
        parts.append(f"PUBYEAR > {int(year_from) - 1}")
    if year_to:
        parts.append(f"PUBYEAR < {int(year_to) + 1}")
    if subject_areas:
        parts.append("(" + " OR ".join(f"SUBJAREA({s})" for s in subject_areas) + ")")
    if doc_types:
        parts.append("(" + " OR ".join(f"DOCTYPE({d})" for d in doc_types) + ")")
    parts.append("SRCTYPE(j)")  # journals only
    return " AND ".join(parts)


def scopus_links(eid: str | None) -> dict[str, str | None]:
    """Scopus record page and 'cited by' list for an EID like 2-s2.0-85012345678."""
    if not eid:
        return {"scopus_url": None, "citedby_url": None}
    scp = eid.rsplit("-", 1)[-1]
    base = "https://www.scopus.com/inward"
    return {
        "scopus_url": f"{base}/record.uri?partnerID=HzOxMe3b&scp={scp}&origin=inward",
        "citedby_url": f"{base}/citedby.uri?partnerID=HzOxMe3b&scp={scp}&origin=inward",
    }


def scholar_url(doi: str | None, title: str | None) -> str | None:
    from urllib.parse import quote_plus
    q = doi or title
    return f"https://scholar.google.com/scholar?q={quote_plus(q)}" if q else None


def parse_entry(e: dict[str, Any]) -> dict[str, Any]:
    doi = e.get("prism:doi")
    return {
        "eid": e.get("eid"),
        "doi": doi.lower() if doi else None,
        "title": e.get("dc:title"),
        "authors": [e["dc:creator"]] if e.get("dc:creator") else [],
        "year": int(e["prism:coverDate"][:4]) if e.get("prism:coverDate") else None,
        "journal": e.get("prism:publicationName"),
        "issn": _fmt_issn(e.get("prism:issn")),
        "eissn": _fmt_issn(e.get("prism:eIssn")),
        "cited_by": int(e.get("citedby-count") or 0),
        "open_access": str(e.get("openaccess", "0")) in ("1", "true"),
        "scholar_url": scholar_url(doi.lower() if doi else None, e.get("dc:title")),
        **scopus_links(e.get("eid")),
    }


def _fmt_issn(v: str | None) -> str | None:
    if not v:
        return None
    v = v.replace("-", "").strip().upper()
    return f"{v[:4]}-{v[4:]}" if len(v) == 8 else v


def search(query: str, max_results: int = 100, sort: str = "-citedby-count") -> dict[str, Any]:
    """Run a Scopus search; pages through results 25 at a time."""
    results: list[dict] = []
    total = 0
    start = 0
    with httpx.Client(timeout=30) as client:
        while start < max_results:
            count = min(25, max_results - start)
            r = client.get(
                f"{BASE}/search/scopus",
                headers=_headers(),
                params={"query": query, "start": start, "count": count, "sort": sort, "view": "STANDARD"},
            )
            if r.status_code != 200:
                raise ScopusError(f"Scopus returned {r.status_code}: {r.text[:300]}")
            sr = r.json().get("search-results", {})
            total = int(sr.get("opensearch:totalResults", 0))
            entries = sr.get("entry", [])
            if not entries or "error" in entries[0]:
                break
            results.extend(parse_entry(e) for e in entries)
            start += len(entries)
            if start >= total:
                break
    return {"total": total, "results": results, "query": query}


def journal_metrics(issn: str, db: DB) -> dict[str, Any]:
    """CiteScore / SJR / SNIP for a journal, cached for 30 days."""
    cached = db.get_metrics(issn)
    if cached is not None:
        return cached
    for attempt in range(4):
        try:
            r = httpx.get(
                f"{BASE}/serial/title/issn/{issn}",
                headers=_headers(),
                params={"view": "STANDARD"},
                timeout=20,
            )
        except httpx.HTTPError:
            return {}
        if r.status_code == 429:  # per-second throttle: wait and retry
            time.sleep(1.5 * (attempt + 1))
            continue
        if r.status_code == 200:
            try:
                data = parse_serial(r.json()["serial-metadata-response"]["entry"][0])
            except (KeyError, IndexError, ValueError):
                data = {}
            db.put_metrics(issn, data)
            return data
        if r.status_code == 404:  # journal not in the Serial Title API: remember that
            db.put_metrics(issn, {})
        return {}
    return {}  # still throttled: not cached, retried on the next search


def parse_serial(entry: dict[str, Any]) -> dict[str, Any]:
    def first_val(key: str) -> float | None:
        lst = (entry.get(key) or {}).get(key[:-4] if key.endswith("List") else key) or []
        if isinstance(lst, dict):
            lst = [lst]
        try:
            return float(lst[0]["$"]) if lst else None
        except (KeyError, ValueError, TypeError):
            return None

    citescore = None
    try:
        citescore = float(entry.get("citeScoreYearInfoList", {}).get("citeScoreCurrentMetric"))
    except (TypeError, ValueError):
        pass
    return {
        "title": entry.get("dc:title"),
        "citescore": citescore,
        "sjr": first_val("SJRList"),
        "snip": first_val("SNIPList"),
    }
