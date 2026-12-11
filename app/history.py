"""Search history: every Scopus search is logged to SQLite and to a CSV file,
shown in the History tab, and exportable as a formatted PDF report."""
from __future__ import annotations

import csv
import json
import time
from datetime import datetime
from pathlib import Path
from typing import Any

from reportlab.lib import colors
from reportlab.lib.enums import TA_LEFT
from reportlab.lib.pagesizes import A4, landscape
from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
from reportlab.lib.units import mm
from reportlab.platypus import Paragraph, SimpleDocTemplate, Spacer, Table, TableStyle

from .db import DB

CSV_FIELDS = ["timestamp", "keywords", "advanced_query", "scopus_query", "filters", "total_in_scopus", "fetched", "after_filters"]
PURPLE = colors.HexColor("#5b2a86")
LIGHT = colors.HexColor("#f3eef8")
GREY = colors.HexColor("#6b7380")


def ensure_table(db: DB) -> None:
    with db.conn() as c:
        c.execute("""CREATE TABLE IF NOT EXISTS searches (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ts REAL, keywords TEXT, raw INTEGER, query TEXT, filters TEXT,
            total INTEGER, fetched INTEGER, kept INTEGER)""")


def describe_filters(f: dict[str, Any]) -> str:
    parts = []
    if f.get("year_from") or f.get("year_to"):
        parts.append(f"Years {f.get('year_from') or '…'}–{f.get('year_to') or '…'}")
    if f.get("min_quality"):
        from .rankings import LEVEL_LABEL, LEVEL_MEANING
        lvl = int(f["min_quality"])
        src = {"ajg": " (AJG only)", "vhb": " (VHB only)"}.get(f.get("quality_source", "either"), "")
        parts.append(f"Journal quality {LEVEL_LABEL[lvl]} ({LEVEL_MEANING[lvl]} or better){src}")
    if f.get("min_ajg"):
        parts.append(f"AJG ≥ {f['min_ajg']}")
    if f.get("min_vhb"):
        parts.append(f"VHB ≥ {f['min_vhb']}")
    if f.get("min_citations"):
        parts.append(f"≥ {f['min_citations']} citations")
    if f.get("ranked_only"):
        parts.append("ranked journals only")
    if f.get("subject_areas"):
        parts.append("Subjects " + ", ".join(f["subject_areas"]))
    sort = {"-citedby-count": "most cited", "-coverDate": "newest", "relevancy": "relevance"}.get(f.get("sort", ""), "")
    if sort:
        parts.append(f"sorted by {sort}")
    return "; ".join(parts) or "no filters"


def log_search(db: DB, csv_path: Path, keywords: str, raw: bool, query: str,
               filters: dict[str, Any], total: int, fetched: int, kept: int) -> None:
    ts = time.time()
    with db.conn() as c:
        c.execute(
            "INSERT INTO searches (ts, keywords, raw, query, filters, total, fetched, kept) VALUES (?,?,?,?,?,?,?,?)",
            (ts, keywords, int(raw), query, json.dumps(filters), total, fetched, kept),
        )
    csv_path.parent.mkdir(parents=True, exist_ok=True)
    new = not csv_path.exists()
    with open(csv_path, "a", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        if new:
            w.writerow(CSV_FIELDS)
        w.writerow([datetime.fromtimestamp(ts).isoformat(timespec="seconds"), keywords, "yes" if raw else "no",
                    query, describe_filters(filters), total, fetched, kept])


def list_searches(db: DB) -> list[dict]:
    with db.conn() as c:
        rows = c.execute("SELECT * FROM searches ORDER BY ts DESC").fetchall()
    out = []
    for r in rows:
        d = dict(r)
        d["filters"] = json.loads(d["filters"] or "{}")
        d["filters_text"] = describe_filters(d["filters"])
        d["raw"] = bool(d["raw"])
        out.append(d)
    return out


def delete_search(db: DB, search_id: int) -> None:
    with db.conn() as c:
        c.execute("DELETE FROM searches WHERE id = ?", (search_id,))


def clear(db: DB) -> None:
    with db.conn() as c:
        c.execute("DELETE FROM searches")


def export_pdf(searches: list[dict], path: Path, saved_articles: list[dict] | None = None) -> Path:
    """Write a formatted search-history report (landscape A4)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    ss = getSampleStyleSheet()
    h1 = ParagraphStyle("h1", parent=ss["Title"], alignment=TA_LEFT, textColor=PURPLE, fontSize=20, spaceAfter=2)
    sub = ParagraphStyle("sub", parent=ss["Normal"], textColor=GREY, fontSize=9)
    h2 = ParagraphStyle("h2", parent=ss["Heading2"], textColor=PURPLE, fontSize=13, spaceBefore=10)
    cell = ParagraphStyle("cell", parent=ss["Normal"], fontSize=8.5, leading=10.5)
    cell_b = ParagraphStyle("cellb", parent=cell, fontName="Helvetica-Bold")
    mono = ParagraphStyle("mono", parent=cell, fontName="Courier", fontSize=7, leading=9, textColor=GREY)
    head = ParagraphStyle("head", parent=cell, fontName="Helvetica-Bold", textColor=colors.white)

    def esc(t: Any) -> str:
        return str(t if t is not None else "").replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

    story: list = [Paragraph("Literature search log", h1)]
    if searches:
        first = datetime.fromtimestamp(min(s["ts"] for s in searches)).strftime("%d %b %Y")
        last = datetime.fromtimestamp(max(s["ts"] for s in searches)).strftime("%d %b %Y")
        span = first if first == last else f"{first} – {last}"
    else:
        span = "no searches yet"
    story.append(Paragraph(
        f"Database: Scopus (Elsevier) · {len(searches)} searches · {span} · "
        f"exported {datetime.now().strftime('%d %b %Y, %H:%M')}", sub))
    story.append(Spacer(1, 6 * mm))

    rows = [[Paragraph(h, head) for h in ("#", "Date", "Search terms and Scopus query", "Filters", "In Scopus", "After filters")]]
    for i, s in enumerate(sorted(searches, key=lambda x: x["ts"]), 1):
        dt = datetime.fromtimestamp(s["ts"])
        rows.append([
            Paragraph(str(i), cell),
            Paragraph(f"{dt.strftime('%d %b %Y')}<br/>{dt.strftime('%H:%M')}", cell),
            [Paragraph(esc(s["keywords"]), cell_b), Paragraph(esc(s["query"]), mono)],
            Paragraph(esc(s.get("filters_text") or describe_filters(s.get("filters") or {})), cell),
            Paragraph(f"{s['total']:,}", cell),
            Paragraph(f"{s['kept']:,}", cell),
        ])
    table = Table(rows, colWidths=[10 * mm, 24 * mm, 120 * mm, 70 * mm, 22 * mm, 22 * mm], repeatRows=1)
    style = [
        ("BACKGROUND", (0, 0), (-1, 0), PURPLE),
        ("VALIGN", (0, 0), (-1, -1), "TOP"),
        ("LINEBELOW", (0, 0), (-1, -1), 0.25, colors.HexColor("#e3e6eb")),
        ("TOPPADDING", (0, 0), (-1, -1), 5),
        ("BOTTOMPADDING", (0, 0), (-1, -1), 5),
    ]
    for r in range(2, len(rows), 2):
        style.append(("BACKGROUND", (0, r), (-1, r), LIGHT))
    table.setStyle(TableStyle(style))
    story.append(table)

    if saved_articles:
        story.append(Paragraph(f"Saved articles ({len(saved_articles)})", h2))
        arows = [[Paragraph(h, head) for h in ("Article", "Journal", "AJG", "VHB", "Year", "Cited")]]
        for a in saved_articles:
            arows.append([
                [Paragraph(esc(a.get("title")), cell_b), Paragraph(esc(a.get("authors")) + (f" · doi:{esc(a['doi'])}" if a.get("doi") else ""), mono)],
                Paragraph(esc(a.get("journal")), cell),
                Paragraph(esc(a.get("ajg") or "–"), cell),
                Paragraph(esc(a.get("vhb") or "–"), cell),
                Paragraph(esc(a.get("year") or ""), cell),
                Paragraph(esc(a.get("cited_by") or 0), cell),
            ])
        at = Table(arows, colWidths=[140 * mm, 70 * mm, 14 * mm, 14 * mm, 14 * mm, 16 * mm], repeatRows=1)
        at.setStyle(TableStyle(style[:5] + [("BACKGROUND", (0, r), (-1, r), LIGHT) for r in range(2, len(arows), 2)]))
        story.append(at)

    def footer(canvas, doc):
        canvas.saveState()
        canvas.setFont("Helvetica", 7.5)
        canvas.setFillColor(GREY)
        canvas.drawString(15 * mm, 8 * mm, "DBA Research · search log")
        canvas.drawRightString(landscape(A4)[0] - 15 * mm, 8 * mm, f"Page {doc.page}")
        canvas.restoreState()

    doc = SimpleDocTemplate(str(path), pagesize=landscape(A4), leftMargin=15 * mm, rightMargin=15 * mm,
                            topMargin=14 * mm, bottomMargin=16 * mm, title="Literature search log",
                            author="DBA Research")
    doc.build(story, onFirstPage=footer, onLaterPages=footer)
    return path
