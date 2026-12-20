# Reply to App Review — Guideline 2.1, Information Needed

Draft. Paste the reply into App Store Connect (Resolution Center) and the same text into
App Review Information → Notes. Attach the screen recording (see the end of this file).

---

Hello,

thank you for the review. Here is the information you asked for.

**1. Screen recording**
Attached. It shows a physical iPhone running the latest iOS (captured via iPhone Mirroring on a
Mac) and starts with launching the app. The built-in demo (Settings → "Try the demo") was switched
on beforehand, so no personal account data appears. It shows the typical flow: search with the
journal rating filter and saving a result, the library, a paper's details, listening to the
abstract, the PDF reader, and the AI features (finding and highlighting the important passages,
screening the paper), then Settings. The app has no account registration, login or account deletion of its
own, no user-generated content that other people can see, and no paid content.

**2. Purpose and target audience**
DBA Research Companion is a research app for doctoral students (DBA, PhD) and master's students in
business and management. Writing a thesis means finding, reading and assessing hundreds of journal
articles, spread over a database (Scopus), a reference manager (Mendeley), PDF readers and notes.
The app brings these steps together: search Scopus with journal quality in view, keep and read the
papers of one's Mendeley library on iPhone, iPad and Mac, highlight and annotate them (synced with
Mendeley), have them read aloud, and use AI to find key passages, screen papers against inclusion
criteria and draft summaries, always quoting the paper so the student can check the answer.

**3. How to access the main features**
No login, key or sample file is needed. On the Search screen (or in Settings) tap "Try the demo".
The app then runs with a sample library, sample search results and sample AI answers, all generated
inside the app; nothing is sent to Mendeley, Scopus or an AI service.
- Library → first paper → Read PDF: the PDF reader, highlights and notes
- In the reader, tap the ✦ icon → "Find the important passages": the AI feature
- In the reader, tap the headphones icon: listening
- Search tab → Search (the field is pre-filled): search with journal ratings
- "Leave demo" in the banner returns to the normal app.

In real use, people enter in Settings their own Scopus API key, sign in to their own Mendeley
account (Mendeley's sign-in page), and optionally add their own Claude or OpenAI API key.

**4. External services**
The app has no server or account of its own. It connects directly from the device to services the
user chooses, with the user's own account or key:
- Elsevier Scopus API: literature search and journal metrics (user's API key)
- Mendeley API: the user's library, folders, PDFs, highlights and notes (OAuth sign-in with the
  user's Mendeley account)
- Anthropic Claude API or OpenAI API: optional AI features (user's own API key, paid by the user
  to the provider)
- OpenAlex and Unpaywall: free metadata and open-access PDF links
- Publisher and university library websites, opened in an in-app browser when the user gets a PDF
- GitHub: one-time download of an open-source on-device text-to-speech voice (sherpa-onnx);
  speech then runs on the device
- A small Cloudflare Worker of the developer that receives a bug report only when the user sends
  one with "Report bug" (declared in App Privacy)

**5. Regional differences**
The app works the same in all regions. Its features depend only on the user's access to the
services above (for example, Scopus access usually comes with a university subscription, and the
AI providers are not available in every country); the demo works everywhere.

**6. Regulated industry or protected third-party material**
The app is not in a regulated industry. It does not include third-party content: journal articles
and PDFs come from the user's own Mendeley library or from publishers the user has access to, and
journal ranking lists are imported by the user from the files they obtained themselves.

**7. In-App Purchase**
None. The app is free, with no purchases or subscriptions.

Best regards,
Dennis Wilsmann

---

## Screen recording — how to record it (Dennis)

On the iPhone (latest iOS), with "Show touches" not needed. Control Center → Screen Recording.
About 2–3 minutes. Uses the demo, so no personal library, keys or e-mail appear.

1. Start recording on the home screen, then tap the DBA Companion icon (the launch must be visible).
2. Search → "Try the demo".
3. Library: scroll, open the first paper, show the abstract.
4. Read PDF: scroll with the thumb on the right, make one highlight, add a note.
5. Tap ✦ → "Find the important passages", show the violet highlights and one answer.
6. Tap the headphones → listen for a few seconds, pause.
7. Search tab → Search, set a journal rating filter, open a result, "Save".
8. Settings: show where keys and Mendeley sign-in go (no real values on screen), "Report bug" exists.
9. Banner → "Leave demo". Stop recording.

The file is in Photos; upload it as an attachment to the reply in App Store Connect.
