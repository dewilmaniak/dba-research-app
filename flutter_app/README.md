# DBA Research (Flutter)

The DBA Research app for iPhone, iPad, Android, Mac and Windows from one codebase. It replaces the
Python desktop app step by step.

## What works

- Sign in to Mendeley: inside the app on phones and tablets; in the normal browser on computers
  (a small server on `localhost:8765` catches Mendeley's redirect).
- Mendeley library: sync, folders (counts include subfolders), papers (unread bold, favourites
  starred), filter and sort.
- Paper details (abstract, AJG / VHB ratings, tags, DOI) and an in-app PDF reader. PDFs are
  downloaded the first time they are opened and kept on the device. Papers without a PDF get a
  "Library" link (Warwick by default) and "Attach PDF…" to upload a PDF downloaded by hand.
- Scopus search, most cited first: keywords or an advanced Scopus query, years, subject areas,
  minimum citations, up to 500 results. The journal-quality filter (AJG 4* … 1 / VHB A+ … D, one
  1–5 scale) and the sort change instantly without searching again. CiteScores load after the
  results and are kept for 30 days. Each result links to DOI, Scopus, its citing articles, Google
  Scholar and the library.
- "Mendeley" on a result adds it to the Mendeley folder *DBA Research* (details from the Mendeley
  catalogue, ratings as tags) with a free PDF when Unpaywall finds one (needs an e-mail in Settings).
- Journal rankings: import the AJG and VHB CSV files in Settings (columns are found automatically,
  the newest edition counts; Excel's semicolons and Windows text work). Lists placed in
  `assets/rankings/ajg.csv` and `vhb.csv` are preloaded on first start; that folder is kept out of
  git because the lists belong to their publishers, so a fresh checkout starts without them.
- Listen: reads the abstract or the whole article, offline. The reference list is skipped, speed
  0.75–2x, back / forward, and where it stopped is kept per paper. The controls stay at the bottom
  of every screen.
  - English is read by a natural voice, Kokoro (speaker Bella, 320 MB, Apache 2.0), on the device
    with sherpa-onnx. Nothing to set up: the app downloads it once in the background from the
    sherpa-onnx releases on GitHub, then it works offline; the
    next passage is made while the current one plays, and if a device is too slow the device voice
    takes over. Other languages, and English without Kokoro, use the device's own voice (Apple,
    Google, Microsoft; Siri voices are closed to apps by Apple).
- Offline: the Mendeley library, all its PDFs (downloaded after each sync unless switched off in
  Settings), the shortlist and reading aloud work without internet.

- Saved (the desktop app's Library tab): bookmark search results, notes, "Get PDF" (free copy via
  Unpaywall, otherwise the library page opens; on computers the PDF you download there is found in
  Downloads automatically, on phones and tablets use "Attach PDF…"), read, listen, "GoodNotes /
  Share…" (share sheet), add to Mendeley with the PDF.
- History: every search with query, filters and counts; export the "Literature search log" as PDF
  (with the saved articles) or CSV.

Coming next: highlights and notes in the reader.

## Mendeley app

Register an app at https://dev.mendeley.com/myapps.html with the flow *Authorization code* and the
redirect URL `http://localhost:8765/auth/mendeley/callback` (the same as the desktop app, so an
existing registration works).

## Where keys are kept

iOS, Android and Windows: the system keychain / keystore / credential store. macOS: a file only the
user can read (`secrets.json`) inside the app's sandbox container, because the macOS keychain asks
for the password or never answers for apps not signed with a Developer ID.

## Developing

```bash
flutter pub get
flutter test                              # unit tests (fake Mendeley server)
flutter test integration_test -d macos    # keys and PDF text on a real device / the Mac
                                          # (PDFs in <app support>/listen-test are read)
flutter run -d macos                      # or an iPhone, iPad, Android device
```

Windows builds need a Windows machine (`flutter build windows`).
