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
- Statements and emails go to Claude as they are, PAN, account numbers, phone and address included (Harsh, 2026-11-12: "lets go with option A", after "if no credential or password is being sent or shared to Claude, no one can actually do anything with that information"). The cleaning code stays, switched off (`Redactor.hideBeforeReading`). The assistant's tool answers go to Claude with bank transaction descriptions as they are, like statement reading, but never passwords or the email addresses the app keeps, taken from its own mailbox and sender records (Harsh, 2026-11-15: "I also agree with option one."). An account's masked number (only its last four characters, shown as ••1234) may also go to Claude as the account's own label, and a description goes as it is even when a bank printed an email address inside it, including one the app also keeps (Harsh, 2026-11-15, after "I'll go with the recommendations for both questions.": "the assistant may see an account’s masked number as its label, and an email address printed inside a bank description goes as it is"). These details go to no other outside service: only security names or codes go out for prices, never amounts, and Firecrawl gets no personal details.
- News: Google News gets one holding or watchlist name per request, as typed (a property area by its locality and city; ‘other’ items never), by the owner’s decision on 2026-11-17; amounts and the blocked personal details never go out; feed sites (BSE, NSE, SEBI, RBI, Mint) get only a plain download.
- Email access is read-only. Never sign in to, open or change a real mailbox.
- Agent memory notes stay out of the change log and undo, so that a delete is real. Harsh, 15 November 2026, answering 'May notes stay out of the app's undo history, so that a delete is real?': 'Yes.'
- App wording is simple, direct and jargon-free, and follows the final look (Friendly tiles, high contrast, Bricolage Grotesque).

## Checking, reviewing and merging (Harsh, 2026-11-11; changed 2026-11-13 and 2026-11-14)

Harsh's rules, 2026-11-13, 5:33 AM IST, in his words: "One: Claude merges its own pull requests without asking me each time, once the separate review is clean and the tests pass, merging only the exact version that was reviewed. Two: Claude tests and verifies every screen change in the running app itself."

Before opening a pull request:

1. Keep it to one goal, well under 1,000 changed lines.
2. Run `swift build` and `swift test`. All tests must pass. Each real bug you fix gets a test that fails before the fix.
3. For any screen change, test and verify it in the running app yourself (rule two). Run it after step 2, on made-up data only, with both `TSP_DATA_DIR` and `TSP_DEMO=1` set:
   `TSP_DATA_DIR=/tmp/tsp-demo TSP_DEMO=1 TSP_SNAPSHOT_DIR=/tmp/tsp-shots "$(swift build --show-bin-path)/TSPApp"`
   Press the buttons and fill in the forms the change touches, check what was saved, and look at every changed screen at full and narrow window widths, for Everyone and for one person. A debug run can click and type inside the app's own window, which needs no screen-recording or accessibility permission. Say in the pull request what you did and what you saw. Harsh is asked to look only for matters of taste, never to find bugs.
4. In a Claude Code project, when the work is finished, check it once with `/code-review high` and fix what `docs/code-review.md` calls a bug. This self-check is not the review. Outside a project there is no separate self-check: `docs/code-review.md` says how the builder starts the review.
5. Fill in the pull request template, with the test results pasted in.

Reviewing follows `docs/code-review.md`, imported at the end of this file. It replaced `REVIEW.md` on 2026-11-14.

Merging (rule one): once a separate review says the pull request is clean and the tests pass, the Claude that opened it merges it without asking Harsh, merging only the exact version that was reviewed. Product decisions still go to Harsh first.

1. Bring the branch up to date with main and run `swift test` again. All tests must pass. If anything changed after the review, the reviewer looks at the new head first.
2. For a screen change, the check in the running app (step 3 above) is done first. Then merge with a merge commit (not squash), pinned to the exact version the reviewer checked: `gh pr merge <number> --merge --match-head-commit <sha>`. If the Mac's permission check refuses the merge, do not work around it: tell Harsh what it asks for.
3. Then tell Harsh in simple words what went in. For a change on the "look closer" list, also say which item it touches, what the review found and fixed, and what the checks could miss. For a change to how data is stored, remind Harsh to press "Back up now" before the new build is installed, once a backup is set up.
4. After merging, build the app with `scripts/build-app.sh --no-install`, then check for yourself whether the app is running (`pgrep -x TSP`, the installed app's process) right before putting the new build in place, instead of asking Harsh to quit it (Harsh, 2026-11-14: "You've been asking me again and again to quit the app when I'm not even using it or I haven't even started it since the last check. Isn't there a way for you to look at what apps are currently up and working on my Mac?"). Install only when the build exited 0 (a signing failure stops it but can leave an unsigned app in `build/`), and only when `codesign -dvv` shows the new app with the same `TeamIdentifier` as the installed one, and signed by a certificate (an `Authority=` line) whenever the installed one is: with `--no-install` the script skips its own check, and a lost team or certificate brings back a keychain box for every item, so on a mismatch stop and tell Harsh. Then, if the app isn't running, move the installed app into `~/Applications/TSP previous builds/`, copy the new one in, and tell Harsh the install is done. If it is open, tell him the install is waiting until he quits it, and do it then. Ask him for anything else only when a step needs his hands, such as a keychain box only he can answer (see the README). For a change to how data is stored, the backup in step 3 still comes first: install only after Harsh has pressed "Back up now", once a backup is set up. If something breaks, undo the merge with `git revert -m 1 <merge commit>` in a new pull request, then fix forward.

"Look closer" list. A pull request that touches any of these is a sensitive change under `docs/code-review.md`, and the note to Harsh after merging names the item and what the checks could miss:

- What is sent to Claude: `Sources/TSPCore/Privacy/`, `Sources/TSPCore/Reading/DocumentReader.swift`, `Sources/TSPCore/Reading/ClaudeClient.swift`, `Sources/TSPCore/Reading/ReadingSchema.swift`, and any new code that calls Claude
- Passwords and the keychain: `Sources/TSPCore/Secrets/`, `Sources/TSPCore/Documents/TextExtractor.swift` (opens locked PDFs), and any new code that reads the keychain
- The app's lock (Touch ID, unlocking, locking on sleep or after time away, and what can be seen or done while locked): all the lock code in `Sources/TSPApp/AppState.swift` (`locked`, `unlock()`, `lock()`, `observeLocking()`, the guard that stops a window opening while locked, and the lock checks in `start()` and `runDaily`), the lock screen and the locked check in `Sources/TSPApp/Screens/RootView.swift`, the menu commands in `Sources/TSPApp/TSPApp.swift`, and any code that decides what shows or runs while the app is locked. Added 2026-11-15 (Harsh went with the recommendation: "As for all the remaining questions, I would just like to go with the recommendation.")
- Email reading: `Sources/TSPCore/Mail/`
- How data is stored, the change history and undo: `Sources/TSPCore/Database/`, `Sources/TSPCore/Model/Store.swift`, `Sources/TSPCore/Memory/`
- Backups and restore: `Sources/TSPCore/Backup/`
- Anything that deletes data, or talks to a new outside address. Tightened in review (2026-11-11): also any change to what is sent to an outside address already in use, such as `Sources/TSPCore/Prices/`
- The build script and the rules files: `scripts/build-app.sh`, `CLAUDE.md`, `docs/code-review.md`

When unsure, treat a change as on the list.

This list was a "your go first" list on trial from 2026-11-11 (Harsh: "Let's have the "your go first" list stay for a couple of days. If we think anything needs to be changed, we'll change it. Otherwise, if everything goes smoothly, then we'll switch to automatic merge."). Rule one replaced the go on 2026-11-13.

## Code review

The review rules are `docs/code-review.md`: when a review runs, who reviews in each place Claude Code works, what a reviewer may report, the reviewer's steps and the proof a merge needs. It is imported here so that every session, every reviewer and the `/code-review` command read it in full:

@docs/code-review.md
