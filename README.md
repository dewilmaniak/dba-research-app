# DBA Research App

A small local web app for finding top-journal articles and keeping them organised:

1. **Search Scopus** (Scopus Search API) and filter by journal ranking (ABS/AJG, VHB-JOURQUAL), citations, CiteScore and year.
2. **Get the full text**: a free open-access copy is downloaded automatically (Unpaywall). Otherwise the app opens the article in **Warwick Library**; you sign in, download the PDF, and the app picks it up from your Downloads folder.
3. **Store locally**: PDFs are renamed `Author_Year_Title.pdf` and moved into your library folder.
4. **Save to Mendeley**: metadata (enriched from the Mendeley catalogue, incl. abstract) plus the PDF, filed into a Mendeley folder.
5. **GoodNotes (optional)**: copies the PDF into an iCloud Drive folder you import into GoodNotes for handwritten notes.

Everything runs on your Mac in its own window (**DBA Research.app**, Dock icon, no browser tab). Links to Warwick Library and publishers open in your normal browser, where your logins live; PDFs open in Preview. API keys live only in `.env`, which is never committed.

## Sharing the app

Every push builds a standalone **DBA-Research.dmg** on GitHub Actions (Apple Silicon, Python included, no setup needed). It contains the app, a short READ ME and the illustrated user guide ([docs/guide](docs/guide/), PDF built from `guide.html`). Download it from the workflow run's artifacts, or push a tag `v1.0` to attach it to a GitHub release. Your own keys are never included: each user enters theirs in Settings, and the packaged app stores them in `~/Library/Application Support/DBA Research`.

## Search history

Every search is logged (History tab, plus `data/search_history.csv`). *Export as PDF* writes a formatted search log, optionally with the saved articles, to `DBA Library/Search logs/`.

## Why downloads are one click per article

Warwick's e-resource conditions forbid systematic downloading (for example scripting the download of many articles). Breaches can get the whole university blocked from a publisher. The app therefore never logs in or downloads through the library on its own: you open each article and click download yourself, and the app does the filing.

## Setup (macOS)

1. Install Python 3.11+ (`brew install python` or from python.org).
2. Clone this repo and double-click **`DBA Research.app`** in the repo folder. On first start it sets up Python (about a minute), creates `.env` from `.env.example` and opens it. Tip: drag the app into the Dock (keep the repo in `~/Documents/dba-research-app`, or leave the .app inside the repo folder).
   - If macOS says the app can't be opened: right-click it → *Open* → *Open* (only needed once).
   - `start.command` starts the same app in the browser instead (handy for debugging). Logs: `data/app.log`.
3. Fill in `.env`:
   - `SCOPUS_API_KEY`: your Elsevier key from https://dev.elsevier.com/apikey/manage
   - `MENDELEY_CLIENT_ID` / `MENDELEY_CLIENT_SECRET`: register an app at https://dev.mendeley.com/myapps.html
     - Redirect URL: `http://localhost:8765/auth/mendeley/callback`
     - Flow: *Authorization code*
   - `UNPAYWALL_EMAIL`: your e-mail address (Unpaywall only asks for it as a contact; no account needed)
   - Folders: `LIBRARY_DIR`, `DOWNLOADS_DIR`, `GOODNOTES_DIR` (defaults are fine)
4. Open the app again. Click **Sign in to Mendeley** (top right) once.
5. Under **Settings → Journal rankings**, upload:
   - the **ABS Academic Journal Guide** as CSV (download from charteredabs.org with your login; open the Excel file and *Save As → CSV*)
   - the **VHB-JOURQUAL** list as CSV (file name must contain `vhb`)

   The app detects title, ISSN and rating columns automatically. If several AJG editions are in the file, the right-most rating column is used.

## Changing keys and folders later

Open **Settings → API keys and folders**. Changes are written to `.env` and take effect at once (no restart). Secret fields show only their last 4 characters; leave them empty to keep the value, or click *Clear*. *Test Scopus key* checks the key. Changing the Mendeley client ID or secret signs you out of Mendeley, so sign in again afterwards.

## Daily use

- **Search** tab: enter keywords (or tick *Advanced Scopus query* to use full Scopus syntax like `TITLE-ABS-KEY("absorptive capacity") AND AUTH(zahra)`), set *Min AJG* to e.g. `3 or better`, and **Save** the articles you want.
- **Library** tab: click **Get PDF**.
  - Open access: downloaded, renamed and sent to Mendeley straight away.
  - Otherwise: Warwick Library Search opens with the DOI. Sign in with your Warwick account, open the full text, download the PDF. Within a few seconds the app finds it in Downloads, moves it into your library and uploads it to Mendeley.
  - Already have the file? Use **Attach PDF file…**.
- **Send to GoodNotes**: copies the PDF into `GOODNOTES_DIR`. In GoodNotes: *+ → Import → Files → iCloud Drive → GoodNotes Inbox*. GoodNotes has no public API, so this last import is manual. Set `GOODNOTES_AUTO=true` to copy every new PDF automatically.

## Library link

`LIBRARY_LINK_TEMPLATE` decides where "Warwick Library" points. The default searches Warwick Library Search (Summon) for the DOI, which shows Warwick's full-text links. If the library gives you an OpenAthens redirector link, use it instead with `{doi_url}`, for example
`https://go.openathens.net/redirector/warwick.ac.uk?url={doi_url}`. The [LibKey Nomad](https://thirdiron.com/downloadnomad/) browser extension, which the library recommends, also adds one-click PDF links on publisher pages.

## Limits

- Your Scopus key returns the first author only and no abstracts. Abstracts and full author lists come from the Mendeley catalogue when you save to Mendeley. With an institutional token from the library (`SCOPUS_INSTTOKEN`) Scopus returns them too.
- Scopus quota: 20,000 searches per week. Journal metrics are cached for 30 days.

## Development

```bash
python3 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt
.venv/bin/python -m pytest -q
.venv/bin/python -m app.main
```

Code layout: `app/scopus.py` (search + journal metrics), `app/rankings.py` (AJG/VHB CSV import), `app/pdfs.py` (naming, Downloads matching, Unpaywall, GoodNotes copy), `app/mendeley.py` (OAuth + documents + files), `app/main.py` (FastAPI routes), `app/static/` (UI).
