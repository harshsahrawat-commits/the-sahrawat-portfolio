# The Sahrawat Portfolio (TSP)

A private Mac app for one person to see and manage everything the family owns and owes: bank accounts, stocks (India and US),
mutual funds, fixed deposits, PPF, gold and silver, insurance, properties, loans, income and spending.

Only code lives here. No statements, figures, account numbers, passwords or keys are ever committed.

## How it works

- **Everything stays on the Mac.** The app runs its own PostgreSQL in `~/Library/Application Support/TSP`, reachable only
  through a socket file in that folder (no network port). FileVault protects it on disk.
- **Every change is logged and can be undone** (History). Database triggers record each change, so nothing skips the log.
- **Reading files.** Drop in a PDF, CSV or Excel statement. macOS's own PDF engine opens it (locked PDFs too, with a password
  from the keychain) and pulls out the text. PAN, account/folio/card numbers, Aadhaar, phone numbers, UPI ids, emails
  and postal addresses are swapped for placeholders before Claude reads it; names, shop names and
  fund names go as they are (Harsh's decision, 2026-11-11). Which model reads what lives in one place,
  `Reading/ModelMix.swift` (Harsh's choice, 2026-11-12): statements by Sonnet 5.5 first, read again by Fable 5.2 only
  when the numbers below don't add up (or Sonnet fails outright), with Sonnet's doubts shown in Needs you; emails by
  Haiku 5.5 first, then Sonnet 5.5 on a doubt (`ReReadRule`). The answer is checked on the Mac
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
| `tsp.google-client` | Google desktop sign-in client ID and secret |
| `tsp.mail` | Gmail sign-in passes and the Yahoo app password, one per mailbox |
| `tsp.pdf-password` | Statement passwords, saved by name |
| `tsp.backup` | Backup passphrase |

## Build and install

```bash
brew install postgresql@18
scripts/build-app.sh
```

This builds `The Sahrawat Portfolio.app` and copies it into `~/Applications`. The app is signed for this Mac only, so after
each update macOS asks once to allow access to the keychain items; choose "Always Allow".

## For development

```bash
swift test
```

Tests use made-up statements and made-up passwords only. `SampleHouseholdTests` runs the whole app end to end on the
sample family. `TSP_LIVE=1 swift test --filter LivePriceTests` checks the real public price sources with public security
codes. `TSP_LIVE_CLAUDE=1 swift test --filter LiveClaudeSampleTests` reads four made-up sample files with the real Claude key
(macOS asks once before the test may use the key) and compares the answers with what the sample expects.

**Model test.** Settings → Claude → "Test the models on made-up files", or from Terminal:

```bash
"$HOME/Applications/The Sahrawat Portfolio.app/Contents/MacOS/TSPApp" --model-check
```

It cleans the sample family's files the way the app does, reads the quick set (6 statements, 4 emails, about 26 reads,
a few dollars) with Haiku, Sonnet and Fable, scores every answer against the known right one, works out the mix (with
its re-reads) and writes a plain report to `~/Library/Application Support/TSP/model-tests`. `--full` reads every sample
file. Running it from the app means macOS asks about the Claude key for this app only.

A debug build can open straight on the sample family in a throwaway folder:

```bash
TSP_DATA_DIR=/tmp/tsp-demo TSP_DEMO=1 "$(swift build --show-bin-path)/TSPApp"
```

## Layout

- `Sources/TSPCore` — database, reading, privacy, mail, prices, backup, totals (no UI).
- `Sources/TSPApp` — the SwiftUI app: the Friendly tiles look in high contrast, Bricolage Grotesque (SIL Open Font License).
- `Tests/TSPCoreTests` — tests with made-up data.
