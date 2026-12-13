# Privacy Policy — DBA Companion

*Last updated: 13 December 2026*

DBA Companion (listed in some places as DBA Research) is an app for finding, reading and listening to academic papers. It is made by
Dennis Wilsmann. This policy covers the app on iPhone, iPad, Mac, Windows and Android.

## In short

- The app has **no server of its own** and **no user account** with us.
- It contains **no analytics, no tracking, no advertising** and no third-party SDKs that collect data.
- The only thing that reaches us is a bug report, and only when you send one yourself.
- Your library, notes, PDFs and listening positions **stay on your device**.
- The app talks only to the services listed below, directly from your device, and only to do
  what you ask it to.

## What is stored on your device

- Your Mendeley library (titles, authors, abstracts, notes) and the PDFs you open or keep offline
- Papers you save from Scopus searches, your notes on them, and your search history
- Journal ranking lists you import
- Where you stopped listening to each paper, and your listening speed
- The English voice for reading aloud (downloaded once, see below)
- The AI results you ask for (highlights, screening, extraction, summaries) and your research
  profile (topic, questions, criteria)

Deleting the app deletes all of this.

## Keys and sign-in

- Your **Scopus API key** (and institution token), your **Mendeley app ID and secret**, and your
  **AI keys** (Claude by Anthropic, OpenAI) and **OpenAlex key** are
  stored in the secure storage of your device (on Apple devices the Keychain). On Apple devices
  they are synced through **iCloud Keychain** to your other Apple devices, end-to-end encrypted by
  Apple, if you use iCloud Keychain. We never see them.
- Your **Mendeley sign-in** is stored only on the device where you signed in.

## Services the app connects to

| Service | When | What is sent |
|---|---|---|
| **Mendeley** (Elsevier), api.mendeley.com | You sign in, sync your library, open a PDF, or add a paper | Your Mendeley sign-in, and the papers and PDFs you add or open |
| **Scopus** (Elsevier), api.elsevier.com | You search | Your search terms and your Scopus API key |
| **Unpaywall**, api.unpaywall.org | You add a paper and have entered an e-mail address for Unpaywall in Settings | The paper's DOI and that e-mail address (Unpaywall asks for it to contact heavy users) |
| **OpenAlex**, api.openalex.org | You look up a paper's details or open-access copy | The paper's DOI or title, and your OpenAlex key if you entered one |
| **Anthropic** (Claude), api.anthropic.com, or **OpenAI**, api.openai.com — whichever you chose | You ask the AI to highlight, screen, extract or summarise a paper | The text of that paper, your research profile, and your own API key. Your use is under your agreement with that provider |
| **Publishers and your university library** | You tap "Get PDF" | The page opens inside the app; you sign in yourself, and the PDF you choose is downloaded |
| **GitHub** (github.com) | Once, after installing | A download of the voice model (no personal data) |

Links you tap (for example to a paper at doi.org, Scopus or Google Scholar, or to your library's
search) open in your browser, and those websites' own privacy policies apply.

Each of these services has its own privacy policy: [Elsevier](https://www.elsevier.com/legal/privacy-policy),
[OpenAlex](https://openalex.org/privacy-policy), [Anthropic](https://www.anthropic.com/legal/privacy),
[OpenAI](https://openai.com/policies/privacy-policy),
[Unpaywall](https://unpaywall.org/legal/privacy), [GitHub](https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement).

## Reading aloud

Text is turned into speech **on your device**: English by a voice model that runs inside the
app, other languages by your device's own voices (Apple, Google or Microsoft). The text of the
papers is not sent anywhere for this.

## Bug reports

"Report bug" sends what you write, a screenshot of the app, the app and system version and the
app's recent error messages to a small service of ours (on Cloudflare), which files it as an issue
in a private GitHub repository that only the developer can read. Nothing is sent unless you tap
Send. The report contains no account or contact details unless you write them in. If the service
cannot be reached, the app opens a pre-filled GitHub issue instead, which you can review and send
yourself.

## Demo

"Try the demo" runs the app with sample data. In the demo, nothing is sent to Mendeley, Scopus or
an AI provider; your own keys and library are not used, and come back when you leave the demo.

## Beta testing (TestFlight)

If you test the app through Apple's TestFlight, Apple shares crash reports and the feedback you
choose to send with us, as described in Apple's TestFlight terms. We use them only to fix the app.

## Children

The app is meant for students and researchers. It is not directed at children.

## Changes and contact

Changes to this policy are published at this address. Questions:
[open an issue on GitHub](https://github.com/dewilmaniak/dba-research-app/issues).
