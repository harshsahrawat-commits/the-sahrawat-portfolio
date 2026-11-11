# The Sahrawat Portfolio (TSP)

A private Mac app for Harsh to see and manage everything the family (Harsh, his mother and his sister) owns and owes.
Swift and SwiftUI, with the app's own private PostgreSQL on the Mac. Claude reads statements after personal details are removed.

## Memory rules (Supermemory)

- This project's conversation record lives in one Supermemory namespace: `finance_platform_main`.
- Always pass this namespace on every Supermemory call. Never change the active space. Read or write another space only when the owner asks for it in the current conversation.
- Nobody saves to Supermemory by hand. The note-taker thread records every project thread, and the Supermemory plugin records Mac sessions (its project setting is in `.claude/.supermemory-claude/config.json`).
- Every Mac (Remote Control) session's brief opens with one line naming the project and thread, for example "Finance platform, Thread 7: build the invoice screen".

## Hard rules

- Never ask for, print, log or read real passwords, API keys or tokens. The Claude API key lives in the keychain item `finance-platform-claude-key`; check it exists without reading it.
- Email passes and PDF passwords live only in the Mac keychain, typed in by Harsh inside the app. Never in the database, backups, logs, GitHub, chat, or anything sent to Claude.
- Build and test with made-up files and made-up passwords only. Never commit statements, figures, account numbers or folio numbers.
- Statements and emails go to Claude as they are, PAN, account numbers, phone and address included (Harsh, 2026-11-12: "lets go with option A", after "if no credential or password is being sent or shared to Claude, no one can actually do anything with that information"). The cleaning code stays, switched off (`Redactor.hideBeforeReading`). These details go to no other outside service: only security names or codes go out for prices, never amounts, and Firecrawl gets no personal details.
- Email access is read-only. Never sign in to, open or change a real mailbox.
- App wording is simple, direct and jargon-free, and follows the final look (Friendly tiles, high contrast, Bricolage Grotesque).

## Checking, reviewing and merging (Harsh, 2026-11-11)

Before opening a pull request:

1. Keep it to one goal, well under 1,000 changed lines.
2. Run `swift build` and `swift test`. All tests must pass.
3. For any screen change, photograph the screens on made-up data and look at each one. Run it after step 2, and only with both `TSP_DATA_DIR` and `TSP_DEMO=1` set:
   `TSP_DATA_DIR=/tmp/tsp-demo TSP_DEMO=1 TSP_SNAPSHOT_DIR=/tmp/tsp-shots "$(swift build --show-bin-path)/TSPApp"`
   Until demo mode stops using the real keychain (PR #4), the Settings photo reads two secret values into the app's memory: the backup passphrase and the Google sign-in secret. They are never shown or sent, and never reach Claude. If macOS asks for keychain access or the run stalls, stop it and tell Harsh. Remove this note once PR #4 is merged.
4. Run `/code-review` on your own change and fix what it finds.
5. Fill in the pull request template, with the test results pasted in.

Reviewing and merging follow REVIEW.md. Read it before you review or merge.

"Your go first" list. A pull request that touches any of these waits for Harsh's go:

- Cleaning statements before Claude reads them: `Sources/TSPCore/Privacy/`, `Sources/TSPCore/Reading/DocumentReader.swift`, `Sources/TSPCore/Reading/ClaudeClient.swift`, `Sources/TSPCore/Reading/ReadingSchema.swift`, and any new code that calls Claude
- Passwords and the keychain: `Sources/TSPCore/Secrets/`, `Sources/TSPCore/Documents/TextExtractor.swift` (opens locked PDFs), and any new code that reads the keychain
- Email reading: `Sources/TSPCore/Mail/`
- How data is stored, the change history and undo: `Sources/TSPCore/Database/`, `Sources/TSPCore/Model/Store.swift`
- Backups and restore: `Sources/TSPCore/Backup/`
- Anything that deletes data, or talks to a new outside address. Tightened in review (2026-11-11): also any change to what is sent to an outside address already in use, such as `Sources/TSPCore/Prices/`
- The build script and the rules files: `scripts/build-app.sh`, `CLAUDE.md`, `REVIEW.md`

When unsure, treat a change as on the list. Ask for the go as REVIEW.md says (Harsh: "For any item on the list, whenever you need my go, ask for it along with explaining what needs it in simple terms."). Everything else is merged by the reviewer, never the builder, once the tests pass and every finding is closed.

The list is on trial from 2026-11-11 (Harsh: "Let's have the "your go first" list stay for a couple of days. If we think anything needs to be changed, we'll change it. Otherwise, if everything goes smoothly, then we'll switch to automatic merge.").
