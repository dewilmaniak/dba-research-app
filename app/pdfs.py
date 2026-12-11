"""Local PDF handling: naming, matching downloads to articles, open-access fetch."""
from __future__ import annotations

import re
import shutil
import time
import unicodedata
from pathlib import Path

import httpx
from pypdf import PdfReader

from .config import settings

DOI_RE = re.compile(r"\b(10\.\d{4,9}/[^\s\"<>]+)", re.I)


def slug(text: str, max_len: int = 60) -> str:
    text = unicodedata.normalize("NFKD", text or "").encode("ascii", "ignore").decode()
    text = re.sub(r"[^A-Za-z0-9]+", "_", text).strip("_")
    return text[:max_len].rstrip("_")


def pdf_filename(article: dict) -> str:
    """Author_Year_Title.pdf, e.g. ``Smith_2021_Dynamic_capabilities_and.pdf``."""
    authors = article.get("authors") or ""
    first = authors.split(";")[0].strip() if isinstance(authors, str) else (authors[0] if authors else "")
    # Scopus gives "Smith J." or "van der Berg A."; Mendeley-style is "Smith, John"
    if "," in first:
        surname = first.split(",")[0]
    elif first:
        tokens = first.split()
        surname = " ".join(t for t in tokens if not re.fullmatch(r"(?:[A-Z]\.-?)+", t)) or tokens[0]
    else:
        surname = "Unknown"
    return f"{slug(surname, 30)}_{article.get('year') or 'nd'}_{slug(article.get('title') or 'untitled')}.pdf"


def is_pdf(path: Path) -> bool:
    try:
        with open(path, "rb") as f:
            return f.read(5) == b"%PDF-"
    except OSError:
        return False


def pdf_text(path: Path, pages: int = 2) -> str:
    try:
        reader = PdfReader(str(path))
        out = []
        for page in reader.pages[:pages]:
            out.append(page.extract_text() or "")
        meta = reader.metadata or {}
        out.extend(str(v) for v in meta.values())
        return "\n".join(out)
    except Exception:  # noqa: BLE001 - broken PDFs simply don't match
        return ""


def _norm(t: str) -> str:
    return re.sub(r"[^a-z0-9]+", " ", (t or "").lower()).strip()


def match_article(path: Path, candidates: list[dict]) -> dict | None:
    """Find which awaited article a downloaded PDF belongs to (DOI first, then title)."""
    text = pdf_text(path)
    low = text.lower()
    for a in candidates:
        if a.get("doi") and a["doi"].lower() in low:
            return a
    ntext = _norm(text)
    for a in candidates:
        t = _norm(a.get("title") or "")
        if len(t) > 20 and t[:60] in ntext:
            return a
    # last resort: filename contains DOI suffix or title words
    name = _norm(path.stem)
    for a in candidates:
        doi = (a.get("doi") or "").lower()
        if doi and _norm(doi.split("/", 1)[-1]) and _norm(doi.split("/", 1)[-1]) in name:
            return a
    return None


def store_pdf(src: Path, article: dict, move: bool = True) -> Path:
    settings.library_dir.mkdir(parents=True, exist_ok=True)
    dest = settings.library_dir / pdf_filename(article)
    if dest.exists() and dest.resolve() != src.resolve():
        dest = dest.with_stem(dest.stem + f"_{int(time.time())}")
    if move:
        shutil.move(str(src), dest)
    else:
        shutil.copy2(src, dest)
    return dest


def scan_downloads(awaiting: list[dict]) -> list[tuple[dict, Path]]:
    """Look for new PDFs in the downloads folder that match awaited articles."""
    if not awaiting or not settings.downloads_dir.is_dir():
        return []
    since = min(a.get("awaiting_since") or 0 for a in awaiting) - 60
    found: list[tuple[dict, Path]] = []
    remaining = list(awaiting)
    for p in sorted(settings.downloads_dir.glob("*.pdf"), key=lambda x: x.stat().st_mtime):
        if p.stat().st_mtime < since or not is_pdf(p):
            continue
        a = match_article(p, remaining)
        if a:
            found.append((a, p))
            remaining.remove(a)
    return found


# --- open access -----------------------------------------------------------

def unpaywall_pdf_url(doi: str) -> str | None:
    if not settings.unpaywall_email or not doi:
        return None
    try:
        r = httpx.get(
            f"https://api.unpaywall.org/v2/{doi}",
            params={"email": settings.unpaywall_email},
            timeout=20,
        )
        if r.status_code != 200:
            return None
        data = r.json()
        best = data.get("best_oa_location") or {}
        if best.get("url_for_pdf"):
            return best["url_for_pdf"]
        for loc in data.get("oa_locations") or []:
            if loc.get("url_for_pdf"):
                return loc["url_for_pdf"]
    except (httpx.HTTPError, ValueError):
        return None
    return None


def download_open_access(article: dict) -> Path | None:
    url = unpaywall_pdf_url(article.get("doi") or "")
    if not url:
        return None
    tmp = settings.data_dir / "tmp_download.pdf"
    tmp.parent.mkdir(parents=True, exist_ok=True)
    try:
        with httpx.stream("GET", url, follow_redirects=True, timeout=60,
                          headers={"User-Agent": "dba-research-app/1.0"}) as r:
            if r.status_code != 200:
                return None
            with open(tmp, "wb") as f:
                for chunk in r.iter_bytes():
                    f.write(chunk)
    except httpx.HTTPError:
        return None
    if not is_pdf(tmp):
        tmp.unlink(missing_ok=True)
        return None
    return store_pdf(tmp, article)


def library_link(doi: str | None) -> str | None:
    if not doi:
        return None
    from urllib.parse import quote
    return settings.library_link_template.format(
        doi=quote(doi, safe=""), doi_url=quote(f"https://doi.org/{doi}", safe="")
    )


def send_to_goodnotes(pdf: Path) -> Path:
    settings.goodnotes_dir.mkdir(parents=True, exist_ok=True)
    dest = settings.goodnotes_dir / pdf.name
    shutil.copy2(pdf, dest)
    return dest
