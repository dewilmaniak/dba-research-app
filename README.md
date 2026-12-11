# DBA Research

A free Mac app for literature searches in business and management research: search **Scopus**, keep only articles from top-ranked journals (**ABS/AJG**, **VHB**), get the PDFs through your **university library**, and file them in **Mendeley** and **GoodNotes**. Every search is logged, so you can document your search strategy.

![Search results filtered to journal quality 3+](docs/guide/img/06-search-results.png)

## Download

**[⬇ Download the latest version (DBA-Research.dmg)](../../releases/latest)** · Apple Silicon Macs (M1 or newer)

Open the .dmg, drag **DBA Research** into Applications, open it. The app is signed and notarized by Apple. The **[user guide (PDF)](docs/guide/DBA%20Research%20-%20User%20Guide.pdf)** walks you through setup step by step, with screenshots.

You need your own free **Scopus API key** ([dev.elsevier.com](https://dev.elsevier.com/apikey/manage)) and access to Scopus through your university. Mendeley is optional.

## Features

- **Scopus search** with year, citation and subject filters. Results are sorted by citations, with links to the citing articles (*Cited by*), the Scopus record, the DOI and Google Scholar.
- **Journal quality filter**: one click on *Any · 1+ · 2+ · 3+ · 4+ · 4\** shows only journals with at least that AJG or VHB rating. Changes apply instantly. CiteScore, SJR and SNIP are shown per journal.
- **PDFs**: open-access copies are downloaded automatically (Unpaywall). Otherwise the article opens in your library's search; you sign in and download it, and the app picks the PDF up from your Downloads folder, renames it `Author_Year_Title.pdf` and files it.
- **Mendeley**: articles (with abstract and PDF) go into a *DBA Research* folder in your Mendeley library.
- **GoodNotes**: PDFs are copied into an iCloud Drive folder for import into GoodNotes.
- **Search history**: every search with its query, filters and result counts; re-run with one click; export as a formatted PDF search log (for the methodology chapter).
- **Private**: runs entirely on your Mac. Keys and data stay in `~/Library/Application Support/DBA Research`.

| Library | Search history |
|---|---|
| ![Library](docs/guide/img/07-library.png) | ![History](docs/guide/img/09-history.png) |

## Fair use of library resources

University licences forbid systematic or automated downloading of articles. The app therefore never downloads through the library by itself: you open each article and click download, and the app only does the filing. Please keep it that way.

## Journal rankings

The ranking lists are not included, because they are published by their owners under their own terms:

- **ABS Academic Journal Guide (AJG)**: [charteredabs.org](https://charteredabs.org) (registration needed). Save the list as CSV.
- **VHB Rating**: [vhbonline.org](https://www.vhbonline.org/en/services/vhb-rating-2024). Save the list as CSV (the file name must contain `vhb`).

Upload both under **Settings → Journal rankings**. Title, ISSN and rating columns are detected automatically.

## Mendeley tab

Shows your own Mendeley library inside the app: folders (with paper counts that include subfolders), papers with abstract, tags and DOI, and the AJG / VHB rating of each journal from your ranking lists. Unread papers have a bold title, favourites a star; papers saved from this app's search carry a *DBA* badge. The library is fetched again the first time you open the tab and whenever you click **Sync now**. PDFs are downloaded the first time you open them and kept in `data/mendeley-files/`. Read-only for now: nothing is changed in Mendeley from this tab. Signing out of Mendeley clears the local copy.

## Library link

By default *Library* links point to Warwick Library Search. Users at other universities can change **Settings → Library link** to their own library's search URL, with `{doi}` (or `{doi_url}`) where the article's DOI goes, for example an OpenAthens redirector:
`https://go.openathens.net/redirector/<your-university-domain>?url={doi_url}`

## Limits

- Without an institutional token, the Scopus API returns only the first author and no abstracts. Abstracts and full author lists are added from the Mendeley catalogue when you save to Mendeley.
- Scopus API quota: 20,000 requests per week per key. Journal metrics are cached for 30 days.

## Running from source

```bash
git clone https://github.com/dewilmaniak/dba-research-app.git
cd dba-research-app
python3 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt
.venv/bin/python -m pytest -q          # tests
.venv/bin/python -m app.desktop        # app window (macOS)
.venv/bin/python -m app.main           # or in the browser at http://localhost:8765
```

From source, keys are read from `.env` in the project folder (see `.env.example`) and can be changed in the app's Settings. `DBA Research.app` in the repo folder is a small launcher for running from source; `start.command` starts the browser version.

Code layout: `app/scopus.py` (search, journal metrics), `app/rankings.py` (AJG/VHB import, quality scale), `app/pdfs.py` (naming, Downloads matching, Unpaywall, GoodNotes), `app/mendeley.py` (OAuth, documents, files), `app/history.py` (search log, PDF export), `app/main.py` (API), `app/desktop.py` (native window), `app/static/` (UI).

## Releases

GitHub Actions ([build-mac.yml](.github/workflows/build-mac.yml)) runs the tests, builds the app with PyInstaller, signs it with a Developer ID, has Apple notarize it, and publishes every signed build of `main` as a release. Signing setup: [docs/SIGNING.md](docs/SIGNING.md). The user guide is built from [docs/guide/guide.html](docs/guide/guide.html).

## Disclaimer

Independent project, not affiliated with or endorsed by Elsevier, Scopus, Mendeley, GoodNotes, Chartered ABS, VHB or the University of Warwick. Use of the Scopus API is subject to Elsevier's API terms.

## License

[MIT](LICENSE)
