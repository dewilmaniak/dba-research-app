# Bug report service

A Cloudflare Worker that takes "Report bug" messages from the DBA Companion app and files them as
issues in the **private** repo `dewilmaniak/dba-companion-bugs`, screenshot included.

- The GitHub token lives only here, as a Cloudflare secret. The app holds none, and its users need
  no GitHub account.
- The repo is private because screenshots show users' libraries.
- One address may send at most 5 reports a minute.

## Set up (once)

1. Create a fine-grained GitHub token at <https://github.com/settings/personal-access-tokens/new>:
   - Repository access: **Only select repositories** → `dba-companion-bugs`
   - Permissions: **Issues** read and write, **Contents** read and write (nothing else)
   - Expiration: up to a year; renew it before then (see below)
2. From this folder:

   ```bash
   npx wrangler login
   npx wrangler deploy
   npx wrangler secret put GITHUB_TOKEN
   ```

   `deploy` prints the address, e.g. `https://dba-companion-bugs.<account>.workers.dev`. It goes into
   `BugReports.endpoint` in `flutter_app/lib/services/bug_report.dart`.
3. Check it: `curl https://…workers.dev/health` answers `{"ok":true}`.

## Renew the token

Make a new one as above, then `npx wrangler secret put GITHUB_TOKEN` again. Until then, reports fail
and the app offers the public GitHub issue page instead.

## Test

```bash
node --test test
```
