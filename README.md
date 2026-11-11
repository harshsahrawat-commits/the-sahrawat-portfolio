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
  and postal addresses are swapped for placeholders before Claude (Fable 5.2) reads it; names, shop names and
  fund names go as they are (Harsh's decision, 2026-11-11). The answer is checked on the Mac
  (opening + money in − money out = closing; units × price = value; CAS totals), duplicates are skipped, and anything that
  doesn't add up is marked "not sure".
- **Email.** Gmail through Google's read-only permission (desktop sign-in in the browser); Yahoo through an app password,
  opened read-only. A one-time scan of senders and subjects proposes the money senders; only those are read each day.
- **Prices.** Mutual funds from AMFI's daily NAV file (downloaded whole, nothing about holdings is sent). Shares from Yahoo
  Finance's public feed (only the ticker is sent). The dollar rate from the European Central Bank (Frankfurter).
- **Backups.** "Back up now" writes an AES-256 encrypted disk image to the pen drive. Passwords are never in it.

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

This builds `The Sahrawat Portfolio.app` and copies it into `~/Applications`. If the "TSP Signing" certificate is on this
Mac (made once in Keychain Access → Certificate Assistant → Create a Certificate, Certificate Type "Code Signing"), every
build is signed with it, so macOS keeps "Always Allow" for the keychain across updates.

The first build signed with it needs Harsh at the screen. macOS asks once to let codesign use the certificate, then the
app asks once for each keychain item it opens: the Claude key, each mailbox, the PDF passwords, the backup passphrase and
Google sign-in. Choose "Always Allow" each time; after that, updates open them without asking. A Claude session that runs
this script must stop and tell Harsh first, and never click these boxes itself.

The certificate lasts one year (Certificate Assistant's default). When it expires the script skips it and signs for this
Mac only, so the boxes come back after each update until a new "TSP Signing" certificate is made; the first build with
the new one asks once per item again. Without the certificate, the app is signed for this Mac only and macOS asks again
after each update.

## For development

```bash
swift test
```

Tests use made-up statements and made-up passwords only. `TSP_LIVE=1 swift test --filter LivePriceTests` checks the real
public price sources with public security codes.

A debug build can run on made-up data (never in the installed app):

```bash
TSP_DATA_DIR=/tmp/tsp-demo TSP_DEMO=1 "$(swift build --show-bin-path)/TSPApp"
```

## Layout

- `Sources/TSPCore` — database, reading, privacy, mail, prices, backup, totals (no UI).
- `Sources/TSPApp` — the SwiftUI app: the Friendly tiles look in high contrast, Bricolage Grotesque (SIL Open Font License).
- `Tests/TSPCoreTests` — tests with made-up data.
