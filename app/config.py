"""Configuration, loaded from environment variables and the .env file.

The Settings tab in the app edits .env through ``save_env`` and reloads it live with
``reload_settings``, so most changes need no restart.
"""
from __future__ import annotations

import os
import re
import sys
from dataclasses import dataclass, fields
from pathlib import Path

from dotenv import load_dotenv

ROOT = Path(__file__).resolve().parent.parent
# Packaged app (PyInstaller): code and assets live inside the .app bundle, while keys and
# data go to ~/Library/Application Support/DBA Research so every user has their own.
FROZEN = bool(getattr(sys, "frozen", False))
RESOURCE_DIR = Path(getattr(sys, "_MEIPASS", ROOT))
USER_DIR = Path.home() / "Library" / "Application Support" / "DBA Research" if FROZEN else ROOT
USER_DIR.mkdir(parents=True, exist_ok=True)
ENV_FILE = USER_DIR / ".env"
load_dotenv(ENV_FILE)


def _path(name: str, default: str) -> Path:
    return Path(os.path.expanduser(os.getenv(name) or default)).resolve()


@dataclass
class Settings:
    scopus_api_key: str = ""
    scopus_insttoken: str = ""
    mendeley_client_id: str = ""
    mendeley_client_secret: str = ""
    mendeley_folder: str = "DBA Research"
    unpaywall_email: str = ""
    library_link_template: str = ""
    library_dir: Path = Path()
    downloads_dir: Path = Path()
    goodnotes_dir: Path = Path()
    goodnotes_auto: bool = False
    port: int = 8765
    data_dir: Path = Path()

    @classmethod
    def from_env(cls) -> "Settings":
        return cls(
            # Scopus / Elsevier
            scopus_api_key=os.getenv("SCOPUS_API_KEY", "").strip(),
            scopus_insttoken=os.getenv("SCOPUS_INSTTOKEN", "").strip(),  # optional, from the library
            # Mendeley (register an app at https://dev.mendeley.com/myapps.html)
            mendeley_client_id=os.getenv("MENDELEY_CLIENT_ID", "").strip(),
            mendeley_client_secret=os.getenv("MENDELEY_CLIENT_SECRET", "").strip(),
            mendeley_folder=os.getenv("MENDELEY_FOLDER", "DBA Research"),
            # Unpaywall needs a contact e-mail (used only as the API's "email" parameter)
            unpaywall_email=os.getenv("UNPAYWALL_EMAIL", "").strip(),
            # Library access link. {doi} and {doi_url} are replaced (URL-encoded).
            library_link_template=os.getenv("LIBRARY_LINK_TEMPLATE")
            or "https://warwick.summon.serialssolutions.com/#!/search?q={doi}",
            # Local folders
            library_dir=_path("LIBRARY_DIR", "~/Documents/DBA Library"),
            downloads_dir=_path("DOWNLOADS_DIR", "~/Downloads"),
            goodnotes_dir=_path("GOODNOTES_DIR", "~/Library/Mobile Documents/com~apple~CloudDocs/GoodNotes Inbox"),
            goodnotes_auto=os.getenv("GOODNOTES_AUTO", "false").lower() == "true",
            # App
            port=int(os.getenv("PORT") or 8765),
            data_dir=_path("DATA_DIR", str(USER_DIR / "data")),
        )

    @property
    def db_path(self) -> Path:
        return self.data_dir / "library.sqlite3"

    @property
    def mendeley_redirect_uri(self) -> str:
        return f"http://localhost:{self.port}/auth/mendeley/callback"


settings = Settings.from_env()

# Values that can be changed in the app's Settings tab: env name -> (label, secret?)
EDITABLE: dict[str, tuple[str, bool]] = {
    "SCOPUS_API_KEY": ("Scopus API key", True),
    "SCOPUS_INSTTOKEN": ("Scopus institutional token (optional)", True),
    "MENDELEY_CLIENT_ID": ("Mendeley client ID", False),
    "MENDELEY_CLIENT_SECRET": ("Mendeley client secret", True),
    "MENDELEY_FOLDER": ("Mendeley folder", False),
    "UNPAYWALL_EMAIL": ("Unpaywall e-mail (open-access PDFs)", False),
    "LIBRARY_LINK_TEMPLATE": ("Library link ({doi} / {doi_url})", False),
    "LIBRARY_DIR": ("PDF library folder", False),
    "DOWNLOADS_DIR": ("Watched downloads folder", False),
    "GOODNOTES_DIR": ("GoodNotes folder", False),
    "GOODNOTES_AUTO": ("Copy every new PDF to GoodNotes (true/false)", False),
}

# DATA_DIR and PORT are read only at startup.
_FIXED_AT_START = ("data_dir", "port")


def reload_settings() -> None:
    """Re-read .env and update the shared settings object in place."""
    load_dotenv(ENV_FILE, override=True)
    new = Settings.from_env()
    for f in fields(Settings):
        if f.name not in _FIXED_AT_START:
            setattr(settings, f.name, getattr(new, f.name))


def _quote(value: str) -> str:
    if value == "" or re.fullmatch(r"[A-Za-z0-9_./:@~+\-{}%!?=&,*]+", value):
        return value
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def save_env(updates: dict[str, str], path: Path | None = None) -> None:
    """Set KEY=value lines in .env, keeping comments and other lines as they are."""
    path = path or ENV_FILE
    for k, v in updates.items():
        if k not in EDITABLE:
            raise ValueError(f"{k} cannot be changed here")
        if "\n" in v or "\r" in v:
            raise ValueError(f"{k}: line breaks are not allowed")
    lines = path.read_text(encoding="utf-8").splitlines() if path.exists() else []
    done: set[str] = set()
    out = []
    for line in lines:
        m = re.match(r"\s*(?:export\s+)?([A-Z0-9_]+)\s*=", line)
        if m and m.group(1) in updates:
            key = m.group(1)
            if key in done:
                continue  # drop duplicate definitions
            out.append(f"{key}={_quote(updates[key])}")
            done.add(key)
        else:
            out.append(line)
    for key, value in updates.items():
        if key not in done:
            out.append(f"{key}={_quote(value)}")
    path.write_text("\n".join(out) + "\n", encoding="utf-8")
    try:
        path.chmod(0o600)
    except OSError:
        pass
    for key, value in updates.items():
        os.environ[key] = value
