"""Journal rankings (ABS/AJG and VHB-JOURQUAL) loaded from CSV files you supply.

Put your files into ``data/rankings/`` as CSV. Column names are detected loosely:

* a title column: "Journal Title", "Title", "Journal", "Zeitschrift" ...
* an ISSN column (optional): "ISSN", "Print ISSN", "eISSN", "Online ISSN"
* a rating column: "AJG 2024", "AJG", "ABS", "Rating", "VHB", "Ranking", "Kategorie"

The file name decides which list it is: names containing "vhb" are VHB,
everything else is treated as AJG/ABS.
"""
from __future__ import annotations

import csv
import re
from dataclasses import dataclass, field
from pathlib import Path

AJG_ORDER = ["4*", "4", "3", "2", "1"]
VHB_ORDER = ["A+", "A", "B", "C", "D"]

TITLE_KEYS = ("journal title", "journal name", "title", "journal", "zeitschrift", "name")
ISSN_KEYS = ("issn", "print issn", "pissn", "eissn", "e-issn", "online issn", "issn online")
RATING_KEYS = ("ajg", "abs", "rating", "vhb", "ranking", "kategorie", "grade", "rank")


def norm_title(t: str) -> str:
    t = t.lower().replace("&", " and ")
    t = re.sub(r"^the\s+", "", t)
    t = re.sub(r"[^a-z0-9 ]+", " ", t)
    return re.sub(r"\s+", " ", t).strip()


def norm_issn(v: str) -> str | None:
    v = re.sub(r"[^0-9Xx]", "", v or "").upper()
    return f"{v[:4]}-{v[4:]}" if len(v) == 8 else None


def norm_rating(v: str, kind: str) -> str | None:
    v = (v or "").strip().upper().replace(" ", "")
    if not v:
        return None
    if kind == "ajg":
        v = v.replace("STAR", "*")
        return v if v in AJG_ORDER else None
    return v if v in VHB_ORDER else None


def _pick(header: list[str], keys: tuple[str, ...]) -> list[int]:
    low = [h.strip().lower() for h in header]
    hits = []
    for k in keys:
        for i, h in enumerate(low):
            if (h == k or h.startswith(k + " ") or h.startswith(k)) and i not in hits:
                hits.append(i)
    return hits


@dataclass
class RankingList:
    kind: str  # "ajg" | "vhb"
    by_issn: dict[str, str] = field(default_factory=dict)
    by_title: dict[str, str] = field(default_factory=dict)

    def lookup(self, issns: list[str | None], title: str | None) -> str | None:
        for i in issns:
            if i and i in self.by_issn:
                return self.by_issn[i]
        if title:
            return self.by_title.get(norm_title(title))
        return None


def load_csv(path: Path, kind: str) -> RankingList:
    rl = RankingList(kind=kind)
    raw = path.read_bytes()
    text = None
    for enc in ("utf-8-sig", "cp1252", "latin-1"):
        try:
            text = raw.decode(enc)
            break
        except UnicodeDecodeError:
            continue
    sample = text[:4096]
    try:
        dialect = csv.Sniffer().sniff(sample, delimiters=",;\t")
    except csv.Error:
        dialect = csv.excel
    rows = list(csv.reader(text.splitlines(), dialect))
    if not rows:
        return rl
    # find the header row (first row that has a title and rating column)
    header_idx = 0
    for i, row in enumerate(rows[:20]):
        if _pick(row, TITLE_KEYS) and _pick(row, RATING_KEYS):
            header_idx = i
            break
    header = rows[header_idx]
    title_cols = _pick(header, TITLE_KEYS)
    issn_cols = _pick(header, ISSN_KEYS)
    rating_cols = [c for c in _pick(header, RATING_KEYS) if c not in title_cols and c not in issn_cols]
    if not title_cols or not rating_cols:
        raise ValueError(f"{path.name}: could not find title and rating columns in {header}")
    # prefer the right-most rating column (newest edition, e.g. "AJG 2024" after "AJG 2021")
    rc = max(rating_cols)
    tc = title_cols[0]
    for row in rows[header_idx + 1:]:
        if len(row) <= max(tc, rc):
            continue
        rating = norm_rating(row[rc], kind)
        if not rating:
            continue
        rl.by_title[norm_title(row[tc])] = rating
        for ic in issn_cols:
            if ic < len(row):
                for part in re.split(r"[,/;\s]+", row[ic]):
                    issn = norm_issn(part)
                    if issn:
                        rl.by_issn[issn] = rating
    return rl


class Rankings:
    def __init__(self, folder: Path):
        self.folder = folder
        self.lists: dict[str, RankingList] = {}
        self.errors: list[str] = []
        self.reload()

    def reload(self) -> None:
        self.lists = {"ajg": RankingList("ajg"), "vhb": RankingList("vhb")}
        self.errors = []
        self.folder.mkdir(parents=True, exist_ok=True)
        for p in sorted(self.folder.glob("*.csv")):
            kind = "vhb" if "vhb" in p.name.lower() else "ajg"
            try:
                rl = load_csv(p, kind)
            except Exception as exc:  # noqa: BLE001 - report any parse problem in the UI
                self.errors.append(str(exc))
                continue
            self.lists[kind].by_issn.update(rl.by_issn)
            self.lists[kind].by_title.update(rl.by_title)

    def status(self) -> dict:
        return {
            "ajg_journals": len(self.lists["ajg"].by_title),
            "vhb_journals": len(self.lists["vhb"].by_title),
            "errors": self.errors,
            "folder": str(self.folder),
        }

    def rate(self, article: dict) -> dict:
        issns = [article.get("issn"), article.get("eissn")]
        return {
            "ajg": self.lists["ajg"].lookup(issns, article.get("journal")),
            "vhb": self.lists["vhb"].lookup(issns, article.get("journal")),
        }


def meets(rating: str | None, minimum: str | None, order: list[str]) -> bool:
    """True if ``rating`` is at least ``minimum`` (no minimum = always true)."""
    if not minimum:
        return True
    if rating not in order:
        return False
    return order.index(rating) <= order.index(minimum)


# One 1–5 quality scale across both lists, so "4+" means AJG 4 / VHB A or better.
AJG_LEVEL = {"4*": 5, "4": 4, "3": 3, "2": 2, "1": 1}
VHB_LEVEL = {"A+": 5, "A": 4, "B": 3, "C": 2, "D": 1}
LEVEL_LABEL = {5: "4*", 4: "4+", 3: "3+", 2: "2+", 1: "1+"}
LEVEL_MEANING = {5: "AJG 4* / VHB A+", 4: "AJG 4 / VHB A", 3: "AJG 3 / VHB B", 2: "AJG 2 / VHB C", 1: "AJG 1 / VHB D"}


def quality_level(ajg: str | None, vhb: str | None, source: str = "either") -> int:
    """0 = not ranked; otherwise 1..5 (best of the lists allowed by ``source``)."""
    levels = []
    if source in ("either", "ajg"):
        levels.append(AJG_LEVEL.get(ajg or "", 0))
    if source in ("either", "vhb"):
        levels.append(VHB_LEVEL.get(vhb or "", 0))
    return max(levels or [0])
