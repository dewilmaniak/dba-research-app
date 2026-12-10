"""Tiny SQLite store for articles, journal metrics and tokens."""
from __future__ import annotations

import json
import sqlite3
import time
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Iterator

SCHEMA = """
CREATE TABLE IF NOT EXISTS articles (
    eid TEXT PRIMARY KEY,
    doi TEXT,
    title TEXT,
    authors TEXT,
    year INTEGER,
    journal TEXT,
    issn TEXT,
    eissn TEXT,
    cited_by INTEGER,
    open_access INTEGER,
    ajg TEXT,
    vhb TEXT,
    status TEXT DEFAULT 'shortlisted',  -- shortlisted | awaiting_pdf | pdf | archived
    pdf_path TEXT,
    mendeley_id TEXT,
    goodnotes_path TEXT,
    notes TEXT,
    added_at REAL,
    awaiting_since REAL
);
CREATE INDEX IF NOT EXISTS idx_articles_doi ON articles(doi);
CREATE TABLE IF NOT EXISTS serial_metrics (
    issn TEXT PRIMARY KEY,
    data TEXT,
    fetched_at REAL
);
CREATE TABLE IF NOT EXISTS kv (
    key TEXT PRIMARY KEY,
    value TEXT
);
"""

ARTICLE_FIELDS = [
    "eid", "doi", "title", "authors", "year", "journal", "issn", "eissn",
    "cited_by", "open_access", "ajg", "vhb",
]


class DB:
    def __init__(self, path: Path):
        self.path = path
        path.parent.mkdir(parents=True, exist_ok=True)
        with self.conn() as c:
            c.executescript(SCHEMA)
            # empty metrics may come from an earlier throttled request: fetch them again
            c.execute("DELETE FROM serial_metrics WHERE data = '{}'")

    @contextmanager
    def conn(self) -> Iterator[sqlite3.Connection]:
        c = sqlite3.connect(self.path)
        c.row_factory = sqlite3.Row
        try:
            yield c
            c.commit()
        finally:
            c.close()

    # --- articles -------------------------------------------------------
    def add_article(self, a: dict[str, Any]) -> None:
        values = {k: a.get(k) for k in ARTICLE_FIELDS}
        if isinstance(values["authors"], list):
            values["authors"] = "; ".join(values["authors"])
        values["open_access"] = int(bool(values["open_access"]))
        cols = ", ".join(values)
        marks = ", ".join(f":{k}" for k in values)
        with self.conn() as c:
            c.execute(
                f"INSERT OR IGNORE INTO articles ({cols}, added_at) VALUES ({marks}, :added_at)",
                {**values, "added_at": time.time()},
            )

    def get(self, eid: str) -> dict | None:
        with self.conn() as c:
            r = c.execute("SELECT * FROM articles WHERE eid = ?", (eid,)).fetchone()
        return dict(r) if r else None

    def list(self) -> list[dict]:
        with self.conn() as c:
            rows = c.execute("SELECT * FROM articles ORDER BY added_at DESC").fetchall()
        return [dict(r) for r in rows]

    def update(self, eid: str, **fields: Any) -> None:
        if not fields:
            return
        sets = ", ".join(f"{k} = :{k}" for k in fields)
        with self.conn() as c:
            c.execute(f"UPDATE articles SET {sets} WHERE eid = :eid", {**fields, "eid": eid})

    def delete(self, eid: str) -> None:
        with self.conn() as c:
            c.execute("DELETE FROM articles WHERE eid = ?", (eid,))

    def awaiting(self) -> list[dict]:
        with self.conn() as c:
            rows = c.execute("SELECT * FROM articles WHERE status = 'awaiting_pdf'").fetchall()
        return [dict(r) for r in rows]

    # --- serial metrics cache -------------------------------------------
    def get_metrics(self, issn: str, max_age: float = 30 * 86400) -> dict | None:
        with self.conn() as c:
            r = c.execute("SELECT data, fetched_at FROM serial_metrics WHERE issn = ?", (issn,)).fetchone()
        if r and time.time() - r["fetched_at"] < max_age:
            return json.loads(r["data"])
        return None

    def put_metrics(self, issn: str, data: dict) -> None:
        with self.conn() as c:
            c.execute(
                "INSERT OR REPLACE INTO serial_metrics VALUES (?, ?, ?)",
                (issn, json.dumps(data), time.time()),
            )

    # --- key/value (tokens etc.) -----------------------------------------
    def kv_get(self, key: str) -> Any:
        with self.conn() as c:
            r = c.execute("SELECT value FROM kv WHERE key = ?", (key,)).fetchone()
        return json.loads(r["value"]) if r else None

    def kv_set(self, key: str, value: Any) -> None:
        with self.conn() as c:
            c.execute("INSERT OR REPLACE INTO kv VALUES (?, ?)", (key, json.dumps(value)))

    def kv_del(self, key: str) -> None:
        with self.conn() as c:
            c.execute("DELETE FROM kv WHERE key = ?", (key,))
