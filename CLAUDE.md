# The Sahrawat Portfolio (TSP)

@docs/working-rules.md
@docs/code-review.md

The two lines above load the owner's rules for every project and the review standard for every repository: copies that the owner's rules robot keeps current from the master repository `claude-working-rules`, never edited here. This file adds what is particular to TSP; where it is stricter than the shared rules, it wins (see "Where this repository is stricter than the shared rules").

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
- Deny rules in `.claude/settings.json` guard Mac and Terminal sessions against the usual ways of breaking these: a force-push, reading `.env` files, installing with `scripts/build-app.sh` and no `--no-install` (merging step 4), deleting the real data folder or dropping a database, deleting a keychain item, and printing a keychain password. They match the command's text, so they are a guard, not a wall: the rules above still hold for any other spelling. Cloud threads do not load them.

## Checking, reviewing and merging (Harsh, 2026-11-11; changed 2026-11-13 and 2026-11-14)

Harsh's rules, 2026-11-13, 5:33 AM IST, in his words: "One: Claude merges its own pull requests without asking me each time, once the separate review is clean and the tests pass, merging only the exact version that was reviewed. Two: Claude tests and verifies every screen change in the running app itself."

Before opening a pull request:

1. Keep it to one goal, well under 1,000 changed lines.
2. Run `swift build` and `swift test`. All tests must pass.
3. For any screen change, test and verify it in the running app yourself (rule two). Run it after step 2, on made-up data only, with both `TSP_DATA_DIR` and `TSP_DEMO=1` set:
   `TSP_DATA_DIR=/tmp/tsp-demo TSP_DEMO=1 TSP_SNAPSHOT_DIR=/tmp/tsp-shots "$(swift build --show-bin-path)/TSPApp"`
   Press the buttons and fill in the forms the change touches, check what was saved, and look at every changed screen at full and narrow window widths, for Everyone and for one person. A debug run can click and type inside the app's own window, which needs no screen-recording or accessibility permission. Say in the pull request what you did and what you saw. Harsh is asked to look only for matters of taste, never to find bugs.
4. When the work is finished, check it once with `/code-review high` and fix what `docs/code-review.md` calls a bug, in a Claude Code project and outside one alike (see "Self-check" under "Where this repository is stricter than the shared rules"). This self-check is not the review.
5. Fill in the pull request template, with the test results pasted in.

Reviewing follows `docs/code-review.md`, imported at the top, with this repository's own lines in "Code review in this project" below.

Merging (rule one): once a separate review says the pull request is clean and the tests pass, the Claude that opened it merges it without asking Harsh, merging only the exact version that was reviewed. Product decisions still go to Harsh first.

1. Bring the branch up to date with main and run `swift test` again. All tests must pass. If anything changed after the review, the reviewer looks at the new head first. The rules robot's copy pull requests are the one exception: they merge themselves with no review and no tests (the "look closer" list).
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
- The build script and the rules files: `scripts/build-app.sh`, `CLAUDE.md`, `.claude/settings.json`, `docs/working-rules.md`, `docs/code-review.md`. The two shared copies in `docs/` change only through the rules robot's own pull requests, which merge themselves with no review and no Mac test run, because they change no code and this repository has no GitHub checks for them to wait on (Harsh, 8 December 2026, 12:42 PM IST, asked whether this may apply to TSP: "A: this project works like my others. Shared-rules copies from claude-working-rules arrive here within minutes and merge without review; my stricter finance lines stay in CLAUDE.md and win."). The lines in "Where this repository is stricter than the shared rules" still win over the copies. Any other change to the copies is a bug.

When unsure, treat a change as on the list.

This list was a "your go first" list on trial from 2026-11-11 (Harsh: "Let's have the "your go first" list stay for a couple of days. If we think anything needs to be changed, we'll change it. Otherwise, if everything goes smoothly, then we'll switch to automatic merge."). Rule one replaced the go on 2026-11-13.

## Where this repository is stricter than the shared rules

The shared rules (`docs/working-rules.md`, `docs/code-review.md`) apply here, except where a line below is stricter; then the line below wins (Harsh, 2026-11-27: "keep the stricter one"; 2026-11-14: "Never loosen a merge rule or an approval this repository already has.").

- Reviewer strength: for a sensitive change, the second reviewer runs on Opus 5.5 or a stronger model at extra high effort, never weaker (Harsh's choice of 12 November 2026). Start it with the command in `docs/code-review.md`, but with `--effort xhigh` in place of `--effort high`. The shared "effort never goes above high", "a second reviewer on Opus 5.5 at high" and "routine review on Sonnet 5.5" do not lower it.
- Merging: after three rounds a finding goes to Harsh, and any finding stops a merge; no finding here is settled another way. The shared "after four reviews, a rare corner case becomes an issue and does not hold the merge" does not apply. `swift build` and `swift test` must also pass before every merge except the rules robot's copy pull requests ("look closer" list).
- Size: a pull request stays well under 1,000 changed lines, and a combined one up to about 400 changed lines and 15 files; both limits hold.
- Memory searches ("Check before asking"): search Supermemory only in the namespace `finance_platform_main`, and read no other space unless Harsh asks in the current conversation (see "Memory rules").
- Issues: every problem found becomes an issue, as the shared rules say. The "Already there" line in "Code review in this project" (a leak, a password, a money error) is the minimum that always gets an issue, not a limit.
- Self-check: the builder checks its finished change once with `/code-review high` before opening the pull request outside a Claude Code project too, where the shared standard has no separate self-check; the review the standard asks for there still follows.

## Code review in this project

`docs/code-review.md` (imported at the top) is the review standard for every repository; it calls this section "This project".

- **Who uses the product:** Harsh, on his own Mac, to see and manage everything his family (Harsh, his mother and his sister) owns and owes: bank accounts, deposits, investments, gold, properties, insurance and loans. A finding says how it affects them, in plain words for an owner who is not an engineer.
- **The default branch is `main`; the required checks are none yet on GitHub (there are no CI workflows and no branch rules).** Before a merge, `swift build` and `swift test` must pass on the commit being merged, and a screen change must have been checked in the running app on made-up data ("Checking, reviewing and merging" above). The rules robot's copy pull requests are the one exception: they merge themselves with no review and no tests (the "look closer" list).
- **A change is sensitive when it touches** anything on the "look closer" list above, which names the real paths: what is sent to Claude, passwords and the keychain, email reading, how data is stored with its change history and undo (the database and its upgrades), backups and restore, anything that deletes data or talks to an outside address, the build script and the rules files (`CLAUDE.md`, `.claude/settings.json` and the two shared copies). Signing in here is the app's lock (Touch ID and unlock, in `Sources/TSPApp/AppState.swift`), which is on that list too. There are no payments, no other people's accounts and no CI workflow files yet.
- **The reviewer thread's model and effort are the owner's choice;** project memory names them, and the test set is there too.
- **Planted faults run on the Mac with `swift test --filter <test class>`,** using the tests beside the broken code. Each test makes its own throwaway PostgreSQL under `/tmp` and uses made-up data only (`Tests/TSPCoreTests/TestSupport.swift`), so a planted fault never touches the real data folder, the real keychain or the installed app. A test that skips without `TSP_LIVE=1` (the public price sources, public codes only) runs with it set, as the standard's step 6 says. `TSP_LIVE_CLAUDE=1` uses the real Claude key, which macOS unlocks only with a keychain answer Harsh gives, so a break that only that test covers is reported as a missing test.
- **A reviewer also checks these** (carried over from `REVIEW.md` when it was retired on 14 November 2026, and from the older one-file `docs/code-review.md` when the shared copy replaced it on 8 December 2026):
  - The reader of a change is never the Claude that wrote it: the reviewer thread, a second session, or the review command's own reviewer, each starting fresh (Harsh, 2026-11-11: "I'm happy with your pick for 3").
  - `/security-review` runs on every pull request here, not only on sensitive ones: a reviewer thread or a second session runs it at step 6 whatever the range, and a builder outside a project runs it beside `/code-review high` and lists its candidates in the summary too. This is stricter than the shared standard and stays.
  - The review runs in a checkout of its own (a git worktree), never in the main checkout and never from `main`. Before `/security-review`, check that `git diff --stat origin/main...HEAD` is not empty: the command takes no target and reads the checked-out commit against `main`.
  - A bug: a PAN, account, folio or card number, Aadhaar, phone number, email or postal address leaves the Mac (for example in a price request, a Firecrawl search, a log or GitHub). These exceptions are Harsh's decisions, not findings. Statements go to Claude as they are (2026-11-12, "lets go with option A"). And the assistant's tool answers may carry bank transaction descriptions to Claude as they are, like statement reading, so a UPI id, a phone number or a masked account number inside a description is not a finding (2026-11-15, choosing option one, "Allow it for the assistant too": "I also agree with option one."). Nor is an account's masked number (only its last four characters, shown as ••1234) given to Claude as the account's own label, or an email address a bank printed inside a description that goes to Claude, including one the app also keeps (2026-11-15, Harsh: "the assistant may see an account’s masked number as its label, and an email address printed inside a bank description goes as it is"). These allowances are for Claude only: no other outside address gets any of these details. Any other such detail in a tool answer (a full account, card or folio number, a PAN, an Aadhaar or a postal address taken from the app's own records), any password, and any email address the app keeps (a mailbox or a mail sender), when it is taken from the app's own records rather than printed in a description, is still a bug.
  - A bug: a password or key is stored, logged, backed up, committed or sent anywhere outside the Mac keychain. Not a finding: a number printed in a statement (a PAN or customer id) that is also that PDF's password, reaching Claude as part of the text; Harsh accepted this on 2026-11-12 ("I don't think this is an issue."). The saved password itself must never be sent.
  - A bug: a money figure is wrong, counted twice, or lost.
  - A bug: a change skips the change history, or cannot be undone. Not a finding: agent memory notes, which stay out of the change log and undo so that a delete is real (Harsh, 15 November 2026, answering "May notes stay out of the app's undo history, so that a delete is real?": "Yes."; in "Hard rules" above). Harsh approved this line on 15 November 2026, 06:03 UTC: "I approve adding the memory nodes exception to the code-review.md file."
  - A bug: the app writes to or changes a mailbox.
  - A bug: a change breaks a rule in `CLAUDE.md`, or leaves a line in it out of date.
  - Not a finding: anything `CLAUDE.md` says may go to Claude as it is, such as names, shop names and fund names (Harsh's decisions); nor style, naming or formatting.
  - Something wrong that was already there before the change: on a line the diff reaches, it is a pre-existing bug as the standard says. Further out, it is still named once in the summary, after the findings or "No findings.", under the words "Already there, not a finding:", and it does not hold the merge. If it is a leak, a password or a money error, the builder also opens a GitHub issue for it.
  - The list of findings opens with how many there are.
  - Each finding gives the file and line, what goes wrong and how you know, never a guess from a name, and names the kind of bug so every copy of it gets fixed, not just one line.
  - Small points that are not bugs are dropped, as the standard says; this replaces the old allowance of at most three small issues per review.
  - Skip `Package.resolved`, fonts, `build/` and `.build/`.
  - Every finding is fixed or closed with a one-line reason, and each real bug fixed comes with a test that fails without the fix (the working rules, "Checks before code"); a fix without one breaks that rule.
  - After the first round, read only what changed since the last review, and never post a finding twice.
  - At most three rounds: if the change is still not clean, stop and bring the approach to Harsh in simple words.
  - A finding that keeps coming back becomes a line in this section, elsewhere in `CLAUDE.md`, or a test.
