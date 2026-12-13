# DBA Companion: capability brief

A cross-platform research companion for a part-time doctoral (DBA) student. It is used to find
top-journal articles, read and annotate them, listen to them and organise them in Mendeley.
It is one Flutter codebase that runs on iPhone, iPad, Android, macOS and Windows.

- Repo: `dewilmaniak/dba-research-app` (public), app in `flutter_app/`, Dart package `dba_research`
- Version: 1.2.0 (released); newer work is on branch `feature/flutter-app`
- User-facing text: English

## What it does

### 1. Search (Scopus)
- Keyword or advanced Scopus queries, with filters for years, subject areas and minimum
  citations. It returns up to 500 results, most cited first.
- **Journal-quality filter** on one 1–5 scale across the ABS/AJG and VHB-JOURQUAL rankings
  (5 = AJG 4* / VHB A+). Changing the filter or the sort does not run the search again.
- CiteScores load after the results and are cached for 30 days.
- **Abstracts** come from Scopus with campus access. When Scopus has none, they come from OpenAlex.
- Each result links to its DOI, Scopus, the papers citing it, Google Scholar and the university
  library (Warwick by default).
- **History**: every search is logged with its query, filters and counts. It exports as a
  "Literature search log" in PDF (with the saved articles) or CSV, for the methods section of a
  systematic review.

### 2. Saved (shortlist)
- Bookmark search results and add notes, mark them read and listen to them.
- **Get PDF**: a free copy via Unpaywall, otherwise the library or publisher page opens inside the
  app. Elsevier articles open at ScienceDirect. On computers the PDF downloaded there is picked up
  from Downloads automatically. On phones you use "Attach PDF…".
- Share to GoodNotes and other apps, or add the article to Mendeley together with its PDF.

### 3. Mendeley library (two-way sync)
- Sign in with OAuth: inside the app on mobile, in the browser on desktop (it catches the
  `localhost:8765` redirect). Settings shows which account is signed in.
- Folder tree (counts include subfolders), papers with unread dots and favourites, filter and sort.
- **Folders**: create folders, drag papers onto folders, and move a paper or keep it in both
  (Finder style: hold ⌥ to keep it in both; a menu on touch screens). Folder chips and a checkbox
  dialog are on the paper page.
- Move papers to the Mendeley trash.
- **Offline-first outbox**: every change applies locally at once and is queued, then sent before
  the next sync. Changes undone before sending are dropped. Retries are safe because each one
  checks Mendeley before creating anything twice.
- All PDFs can be kept on the device for offline use.

### 4. Paper page and PDF reader
- Abstract, AJG/VHB ratings, tags, DOI and folders.
- PDF reader with **highlights and notes synced with Mendeley's annotations**, notes in the margin,
  "Remove all highlights", and Replace or Attach PDF.
- **Sources panel**: the paper's references and the papers citing it (OpenAlex), each one click
  from search, saved or the library.
- A paper is marked read when its PDF is opened.

### 5. Listen (text-to-speech, offline)
- Reads the abstract, the whole article or only the highlights. The reference list is skipped.
- Natural English voice **Kokoro** runs on the device (sherpa-onnx, downloaded once, 320 MB).
  Other languages use the system voice.
- Speed from 0.75 to 2x, chapter and paragraph jumps, "read from here", subtitles and scrubbing.
  The sentence being read is marked in the PDF and followed word by word. The position is kept per
  paper. The player bar stays on every screen.
- iOS: keeps reading with the screen locked, like a podcast; lock screen, Control Center,
  headphones and car can play, pause and jump a paragraph. In the background the device's best
  voice reads (a "Premium" voice from Settings → Accessibility → Spoken Content sounds best):
  iOS allows a background app less than one processor core, too little for Kokoro, and ends an
  app that uses more. Back in front, Kokoro takes over again.
- Planned: Kokoro also in the background, from a store of sentences made ahead while the app is
  open ("12 min ready"); made slowly under the limit in the background; the device's voice only
  when the store runs out.

### 6. AI research assistant (bring your own key: Claude or OpenAI)
Every task reads the paper against the user's **research profile** from Settings: topic, research
questions, inclusion and exclusion criteria, and extraction fields. Results are cached per paper.
- **Key passages**: 8–15 verbatim quotes, each with a kind and a reason. They become coloured
  highlights in the PDF and can be removed in one go.
- **Screening**: include, exclude or unclear, with per-criterion evidence (systematic review).
- **Data extraction**: fills the user's extraction form from the paper.
- **Summary**: about 150 words for the literature review.
- Exports screening and extraction results as a table.
- Claude uses prompt caching, so tasks after the first on the same paper are cheaper and faster.
  Keys are kept only in the system keychain.

### 7. Other
- **Report a bug**: a screenshot and a description become a GitHub issue. This works without a
  GitHub account, through a Cloudflare worker in `bug-worker/`.
- A link to log a supervisor meeting (WBS).
- Journal rankings come from AJG and VHB CSV files imported in Settings. Columns are detected
  automatically. The ranking lists are not in git because of their licences.

## Tech and architecture
- Flutter 3 / Dart. Main packages: `http`, `sqlite3`, `pdfrx` (PDF rendering), `webview_flutter`,
  `sherpa_onnx` (TTS), `flutter_tts`, `flutter_secure_storage`, `pdf`, `share_plus`.
- **APIs**: Mendeley REST, Scopus (Elsevier), OpenAlex, Unpaywall, Anthropic Messages API and
  OpenAI Chat Completions, both with JSON-schema answers.
- **Storage**: SQLite for the library mirror, annotations, the outbox, search history and AI
  results. Secrets are kept in the keychain, keystore or credential store. On macOS they go in a
  sandboxed file instead.
- **Tests**: about 100 unit tests against a fake Mendeley server, including a simulation of lost
  answers. There are also integration tests for keys and PDF text.
- **Releases**: GitHub Actions build a Mac app (signed with Developer ID and notarized), a Windows
  Inno Setup installer and a signed Android build. iOS is ready for TestFlight.

## Ground rules this project follows
- The user's Mendeley data is never changed without them asking.
- No API keys in code or repo; AI keys live only in the system keychain.
- Library or publisher downloads happen one at a time, only after the user signs in themselves.
  There are no bulk downloads and no bot-check bypassing.
- Ranking CSVs (AJG/VHB) are never committed.
