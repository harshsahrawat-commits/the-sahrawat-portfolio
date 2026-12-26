# The Sahrawat Portfolio (TSP)

A private Mac app for one person to see and manage everything the family owns and owes: bank accounts, stocks (India and US),
mutual funds, fixed deposits, PPF, gold and silver, insurance, properties, loans, income and spending.

Only code lives here. No statements, figures, account numbers, passwords or keys are ever committed.

## How it works

- **Everything stays on the Mac.** The app runs its own PostgreSQL in `~/Library/Application Support/TSP`, reachable only
  through a socket file in that folder (no network port). FileVault protects it on disk.
- **Every change is logged and can be undone** (History). Database triggers record each change, so nothing skips the log.
- **Reading files.** Drop in a PDF, CSV or Excel statement. macOS's own PDF engine opens it (locked PDFs too, with a password
  from the keychain) and pulls out the text, which goes to Claude as it is (Harsh's decision, 2026-11-12: only passwords
  stay private; the cleaning code is kept, switched off with `Redactor.hideBeforeReading`). Which model reads what lives in
  one place, `Reading/ModelMix.swift` (Harsh's choice, 2026-11-12): statements by Sonnet 5.5 first, read again by Fable 5.2
  only when the numbers below don't add up (or Sonnet's answer can't be used), with Sonnet's doubts shown in Needs you;
  emails by Haiku 5.5 first, then Sonnet 5.5 on a doubt (`ReReadRule`). The answer is checked on the Mac
  (opening + money in − money out = closing; units × price = value; CAS totals), duplicates are skipped, and anything that
  doesn't add up is marked "not sure".
- **Email.** Gmail through Google's read-only permission (desktop sign-in in the browser); Yahoo through an app password,
  opened read-only. A one-time scan of senders and subjects proposes the money senders; only those are read each day.
- **Prices.** Mutual funds from AMFI's daily NAV file (downloaded whole, nothing about holdings is sent). Shares from Yahoo
  Finance's public feed (only the ticker is sent). The dollar rate from the European Central Bank (Frankfurter).
- **Backups.** "Back up now" writes an AES-256 encrypted disk image to the pen drive. Passwords are never in it.
- **Sample family.** Settings → "Show the sample family" loads a made-up household (Kabir, Lata and Riya Sample) into its own
  folder, `~/Library/Application Support/TSP Sample`, with its own database. Their statements (Excel, CSV, locked PDFs, a phone
  scan), emails in three made-up mailboxes, property and gold go through the same steps as real files, except that a script
  answers instead of Claude, so it costs nothing. A banner shows on every screen while it is loaded. "Remove sample data" deletes
  that folder in one step and reopens the real data, which is never touched.

## Secrets

All secrets live only in the Mac keychain, typed in by Harsh:

| Keychain item | What |
|---|---|
| `finance-platform-claude-key` | Claude API key (added with the Terminal command in Settings) |
| `tsp.firecrawl-key` | Firecrawl key for the wider web part of a news look-up (Settings, Wider web search) |
| `tsp.google-client` | Google desktop sign-in client ID and secret |
| `tsp.mail` | Gmail sign-in passes and the Yahoo app password, one per mailbox |
| `tsp.pdf-password` | Statement passwords, saved by name |
| `tsp.backup` | Backup passphrase |

## Build and install

```bash
brew install postgresql@18
scripts/build-app.sh
```

This builds `The Sahrawat Portfolio.app` and copies it into `~/Applications`, signed with the best certificate on this
Mac: an "Apple Development" one if there is one (free: add an Apple ID in Xcode → Settings → Accounts), otherwise the
self-made "TSP Signing", otherwise for this Mac only. If a certificate is there but signing fails, nothing is installed
and the script shows codesign's error.

Keychain boxes after an update: macOS asks once for each keychain item the new build opens (the Claude key, each
mailbox, the PDF passwords, the backup passphrase, Google sign-in, the Firecrawl key); choose "Always Allow" each time. With "TSP Signing" or no certificate, it asks again
after every update that changes the code: macOS ties "Always Allow" to that exact build unless the certificate is
Apple-issued (tested 2026-11-12). With the "Apple Development" certificate (made 2026-11-12), the first build signed
with it asks once per item; later updates are expected not to ask again, which the second such update will confirm.
An Apple Development certificate counts only once macOS trusts it: Apple's "Worldwide Developer Relations - G3"
certificate must be in the keychain (from apple.com/certificateauthority). Before building, the script refuses (and installs
nothing) when the new app would lose what the installed one has: its team, or any certificate at all, since either
would bring back a box for every item. `TSP_ALLOW_NEW_SIGNATURE=1` overrides that. With `--no-install` it skips that
check, so whoever then copies the build in compares the two apps' `TeamIdentifier` and certificate first (CLAUDE.md, merging step 4).

Whoever installs a new build first checks that the app isn't running (`pgrep -x TSP`) rather than asking Harsh to quit
it (CLAUDE.md, merging step 4). If a keychain box appears, only Harsh answers it: a Claude session never clicks one, and
tells Harsh when one is waiting. "TSP Signing" lasts one year (Certificate Assistant's default); once it
has expired the script skips it and says so. The Apple Development certificate also lasts one year; Xcode renews it.

## For development

```bash
swift test
```

GitHub runs `swift build` and `swift test` on its own Mac machines for every pull request and every change to `main`
(`.github/workflows/checks.yml`), with no secrets and no keychain. The same check runs `scripts/check-no-personal-data.sh`,
which stops any statement, data file or key, and any PAN-, Aadhaar-, card-, account- or phone-shaped number or personal
webmail address that isn't on the made-up list `scripts/made-up-values.txt`. Every checkout, a fresh cloud clone included, runs it on every commit's files and message before the commit is made once
`git config core.hooksPath .githooks` is set; GitHub's run comes only after a push, when a commit is already public.
`scripts/test-check-no-personal-data.sh` tests the guard itself.

Tests use made-up statements and made-up passwords only. `SampleHouseholdTests` runs the whole app end to end on the
sample family. `TSP_LIVE=1 swift test --filter LivePriceTests` checks the real public price sources with public security
codes. `TSP_LIVE_CLAUDE=1 swift test --filter LiveClaudeSampleTests` reads four made-up sample files with the real Claude key
(macOS asks once before the test may use the key) and compares the answers with what the sample expects.

**Model test.** Settings → Claude → "Test the models on made-up files", or from Terminal:

```bash
"$HOME/Applications/The Sahrawat Portfolio.app/Contents/MacOS/TSP" --model-check
```

It cleans the sample family's files the way the app does, reads the quick set (6 statements, 4 emails, about 26 reads,
a few dollars) with Haiku, Sonnet and Fable, scores every answer against the known right one, works out the mix (with
its re-reads) and writes a plain report to `~/Library/Application Support/TSP/model-tests`. `--full` reads every sample
file. Running it from the app means macOS asks about the Claude key for this app only.

**Ask live check.** The same way, with `--ask-check`: about 45 questions with known answers to the real assistant, real news
look-ups and one daily news run, on the made-up sample family only. It costs about $1.50 and stops at $7. `--only news` (or
`figures`, `changes`, `notes`, `tricks`) runs one group. Run it, with Harsh's OK, after a change to the assistant's
instructions or tools.

A debug build can open straight on the sample family in a throwaway folder:

```bash
TSP_DATA_DIR=/tmp/tsp-demo TSP_DEMO=1 "$(swift build --show-bin-path)/TSPApp"
```

Or on the family's own figures, for checks: `TSP_FAMILY_FILE` names a family file kept on the Mac outside git
(`Sources/TSPCore/Sample/FamilyFile.swift` describes it), and a fresh throwaway folder gets a copy of them. The real
data folder is never opened, the assistant, its note check and the news are stand-ins, and no file is read, so
nothing reaches Claude. Reading files and mail is checked on the sample family, whose made-up papers it knows.

```bash
data="$(mktemp -d /tmp/tsp-check-XXXX)" &&
  TSP_DATA_DIR="$data" TSP_DEMO=1 TSP_FAMILY_FILE=/path/to/family-for-app-checks.json "$(swift build --show-bin-path)/TSPApp"
```

Afterwards, quit the app and remove the throwaway folder, as the last step of the skill `verify`
(`.claude/skills/verify/SKILL.md`) says: it holds the family's figures without the app's lock.

## Layout

- `Sources/TSPCore` — database, reading, privacy, mail, prices, backup, totals (no UI).
- `Sources/TSPApp` — the SwiftUI app: the Friendly tiles look in high contrast, Bricolage Grotesque (SIL Open Font License).
- `Tests/TSPCoreTests` — tests with made-up data.
