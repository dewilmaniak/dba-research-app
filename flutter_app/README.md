# DBA Research (Flutter)

The DBA Research app for iPhone, iPad, Android, Mac and Windows from one codebase. It replaces the
Python desktop app step by step.

## What works

- Sign in to Mendeley: inside the app on phones and tablets; in the normal browser on computers
  (a small server on `localhost:8765` catches Mendeley's redirect).
- Mendeley library: sync, folders (counts include subfolders), papers (unread bold, favourites
  starred), filter and sort.
- Paper details (abstract, tags, DOI) and an in-app PDF reader. PDFs are downloaded the first time
  they are opened and kept on the device.
- Settings: each person enters their own Mendeley app ID and secret and their Scopus key.

Coming next: Scopus search with AJG / VHB journal ratings, open-access PDFs (Unpaywall), search
history, highlights and notes in the reader.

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
flutter test integration_test -d macos    # keys on a real device / the Mac
flutter run -d macos                      # or an iPhone, iPad, Android device
```

Windows builds need a Windows machine (`flutter build windows`).
