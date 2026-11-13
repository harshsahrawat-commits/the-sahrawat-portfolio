# The Sahrawat Portfolio (TSP)

A private Mac app for Harsh to see and manage everything the family (Harsh, his mother and his sister) owns and owes.
Swift and SwiftUI, with the app's own private PostgreSQL on the Mac. Claude reads statements as they are; passwords are never sent to it.

## Memory rules (Supermemory)

- This project's conversation record lives in one Supermemory namespace: `finance_platform_main`.
- Always pass this namespace on every Supermemory call. Never change the active space. Read or write another space only when the owner asks for it in the current conversation.
- Nobody saves to Supermemory by hand. The note-taker thread records every project thread, and the Supermemory plugin records Mac sessions (its project setting is in `.claude/.supermemory-claude/config.json`).
- Every Mac (Remote Control) session's brief opens with one line naming the project and thread, for example "Finance platform, Thread 7: build the invoice screen".

## Hard rules

- Never ask for, print, log or read real passwords, API keys or tokens. The Claude API key lives in the keychain item `finance-platform-claude-key`; check it exists without reading it.
- Email passes and PDF passwords live only in the Mac keychain, typed in by Harsh inside the app. Never in the database, backups, logs, GitHub, chat, or anything sent to Claude. Known exception, accepted by Harsh (2026-11-12: "I don't think this is an issue."): a number printed in a statement, such as a PAN or customer id, may also be that PDF's password, and it goes to Claude as printed with the rest of the text. The saved password itself is never sent.
- Build and test with made-up files and made-up passwords only. Never commit statements, figures, account numbers or folio numbers.
- Statements and emails go to Claude as they are, PAN, account numbers, phone and address included (Harsh, 2026-11-12: "lets go with option A", after "if no credential or password is being sent or shared to Claude, no one can actually do anything with that information"). The cleaning code stays, switched off (`Redactor.hideBeforeReading`). These details go to no other outside service: only security names or codes go out for prices, never amounts, and Firecrawl gets no personal details.
- Email access is read-only. Never sign in to, open or change a real mailbox.
- App wording is simple, direct and jargon-free, and follows the final look (Friendly tiles, high contrast, Bricolage Grotesque).

## Checking, reviewing and merging (Harsh, 2026-11-11; changed 2026-11-13)

Harsh's rules, 2026-11-13, 5:33 AM IST, in his words: "One: Claude merges its own pull requests without asking me each time, once the separate review is clean and the tests pass, merging only the exact version that was reviewed. Two: Claude tests and verifies every screen change in the running app itself."

Before opening a pull request:

1. Keep it to one goal, well under 1,000 changed lines.
2. Run `swift build` and `swift test`. All tests must pass.
3. For any screen change, test and verify it in the running app yourself (rule two). Run it after step 2, on made-up data only, with both `TSP_DATA_DIR` and `TSP_DEMO=1` set:
   `TSP_DATA_DIR=/tmp/tsp-demo TSP_DEMO=1 TSP_SNAPSHOT_DIR=/tmp/tsp-shots "$(swift build --show-bin-path)/TSPApp"`
   Press the buttons and fill in the forms the change touches, check what was saved, and look at every changed screen at full and narrow window widths, for Everyone and for one person. A debug run can click and type inside the app's own window, which needs no screen-recording or accessibility permission. Say in the pull request what you did and what you saw. Harsh is asked to look only for matters of taste, never to find bugs.
4. Run `/code-review` on your own change and fix what it finds.
5. Fill in the pull request template, with the test results pasted in.

Reviewing and merging follow REVIEW.md. Read it before you review or merge.

Merging (rule one): once a separate review says the pull request is clean and the tests pass, the Claude that opened it merges it without asking Harsh, merging only the exact version that was reviewed (`--match-head-commit`). Then it tells Harsh in simple words what went in. Product decisions still go to Harsh first.

"Look closer" list. A pull request that touches any of these gets the deeper review in REVIEW.md, and the note to Harsh after merging names the item and what the checks could miss:

- What is sent to Claude: `Sources/TSPCore/Privacy/`, `Sources/TSPCore/Reading/DocumentReader.swift`, `Sources/TSPCore/Reading/ClaudeClient.swift`, `Sources/TSPCore/Reading/ReadingSchema.swift`, and any new code that calls Claude
- Passwords and the keychain: `Sources/TSPCore/Secrets/`, `Sources/TSPCore/Documents/TextExtractor.swift` (opens locked PDFs), and any new code that reads the keychain
- Email reading: `Sources/TSPCore/Mail/`
- How data is stored, the change history and undo: `Sources/TSPCore/Database/`, `Sources/TSPCore/Model/Store.swift`
- Backups and restore: `Sources/TSPCore/Backup/`
- Anything that deletes data, or talks to a new outside address. Tightened in review (2026-11-11): also any change to what is sent to an outside address already in use, such as `Sources/TSPCore/Prices/`
- The build script and the rules files: `scripts/build-app.sh`, `CLAUDE.md`, `REVIEW.md`

When unsure, treat a change as on the list.

This list was a "your go first" list on trial from 2026-11-11 (Harsh: "Let's have the "your go first" list stay for a couple of days. If we think anything needs to be changed, we'll change it. Otherwise, if everything goes smoothly, then we'll switch to automatic merge."). Rule one replaced the go on 2026-11-13.
