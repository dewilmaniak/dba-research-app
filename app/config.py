"""Configuration, loaded from environment variables (and an optional .env file)."""
from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

from dotenv import load_dotenv

ROOT = Path(__file__).resolve().parent.parent
load_dotenv(ROOT / ".env")


def _path(name: str, default: str) -> Path:
    return Path(os.path.expanduser(os.getenv(name, default))).resolve()


@dataclass
class Settings:
    # Scopus / Elsevier
    scopus_api_key: str = os.getenv("SCOPUS_API_KEY", "")
    scopus_insttoken: str = os.getenv("SCOPUS_INSTTOKEN", "")  # optional, from the library

    # Mendeley (register an app at https://dev.mendeley.com/myapps.html)
    mendeley_client_id: str = os.getenv("MENDELEY_CLIENT_ID", "")
    mendeley_client_secret: str = os.getenv("MENDELEY_CLIENT_SECRET", "")
    mendeley_folder: str = os.getenv("MENDELEY_FOLDER", "DBA Research")

    # Unpaywall needs a contact e-mail (used only as the API's "email" parameter)
    unpaywall_email: str = os.getenv("UNPAYWALL_EMAIL", "")

    # Library access link. {doi} and {doi_url} are replaced (URL-encoded).
    # Default: Warwick Library Search (Summon), which shows Warwick's full-text links.
    library_link_template: str = os.getenv(
        "LIBRARY_LINK_TEMPLATE",
        "https://warwick.summon.serialssolutions.com/#!/search?q={doi}",
    )

    # Local folders
    library_dir: Path = _path("LIBRARY_DIR", "~/Documents/DBA Library")
    downloads_dir: Path = _path("DOWNLOADS_DIR", "~/Downloads")
    goodnotes_dir: Path = _path(
        "GOODNOTES_DIR",
        "~/Library/Mobile Documents/com~apple~CloudDocs/GoodNotes Inbox",
    )
    goodnotes_auto: bool = os.getenv("GOODNOTES_AUTO", "false").lower() == "true"

    # App
    port: int = int(os.getenv("PORT", "8765"))
    data_dir: Path = _path("DATA_DIR", str(ROOT / "data"))

    @property
    def db_path(self) -> Path:
        return self.data_dir / "library.sqlite3"

    @property
    def mendeley_redirect_uri(self) -> str:
        return f"http://localhost:{self.port}/auth/mendeley/callback"


settings = Settings()
