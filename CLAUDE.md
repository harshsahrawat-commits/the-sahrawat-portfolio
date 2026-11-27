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

<!-- portable-workflow-rules-start -->
## Working rules (apply in every project)

These are the owner's development-workflow habits. A project's own CLAUDE.md may add to them or be stricter; it never needs to repeat them.


Also copy these rules into this project's instructions, word for word.

- **Choose the model for the job, latest generation only, following Anthropic's guide "Which Claude model should you build with?" (claude.dev, 9 November 2026).** Everyday building runs on Opus 5.5 at medium, and at high for hard work. A well-scoped fix or a change built to a clear spec runs on Sonnet 5.5 at medium. Routine review runs on Sonnet 5.5 at medium; a sensitive change is reviewed on Opus 5.5 at high. Subagents that search files, read logs or summarise run on Haiku 5.5 or Sonnet 5.5. Fable 5.2 is for a major migration, a large refactor or architecture planning. Code edits and judgment calls stay on the main model. Effort never goes above high: if high is not enough, try the next model up at a lower effort. Check the guide and the model ids against Anthropic's docs before changing this line.
- **Never switch model inside a running session.** A different model means a fresh session with a short written hand-over.
- **Brief precisely and keep context lean.** Every turn re-reads the whole context, so a precise, well-scoped brief and a short session cost less than a long wandering one.
- **Small pull requests, one goal each.** The description says what changed, why, and how it was checked.
- **Combine small changes of the same kind that could each be reverted on their own** (for example several small bug fixes in one area) into one pull request, up to about 400 changed lines and 15 files. Never mix refactors with behaviour changes. A database migration always goes in its own pull request. A combined pull request that fails its checks is split, not retried. The reason: fewer check runs and fewer review rounds (Google small-change guide; SmartBear/Cisco study on 200-400 lines per review; GitLab and Stripe on shipping migrations alone; the owner, 27 November 2026).
- **Review once per pull request, on the version to be merged.** Not after each edit. It runs again only when the pull request changes after its review, and then reads only what changed.
- **The builder checks its own change once before opening the pull request** (`/code-review high`, always typing the level), and a reader that did not write the change reviews it before it merges. The proof a merge needs is a clean review of the head commit and green required checks on that same commit; merge locked to that commit (`gh pr merge --match-head-commit <sha>`).
- **Three rounds that leave a finding unsettled go to the owner.** After four reviews of one pull request, a further finding that is a rare corner case becomes a GitHub issue and does not hold the merge, unless it touches a sensitive area the project names (sign-in, who can see what, payments, personal data); those still stop the merge.
- **Keep building while you wait.** When an open pull request waits for checks or a review, work on the next independent piece on a branch stacked on it. Nobody sits idle behind a queue. If a session can push to only one branch, hand the independent work to a sibling session.
- **Sensitive areas are named by each project** (for example the database, signing in, payments, personal data, CI workflows). Those get the stronger reviewer and the owner's approval where the project says so.
- **Fresh session after a group of four to six pull requests.** Write a short hand-over (what merged, what comes next, open issues, files to read first) and continue in a new session, because every turn re-reads the whole history.
- **Every problem found becomes an issue.** Search first; add to an existing one rather than duplicate. Close it only when fully done, naming the pull request and the evidence.
- **Documentation says what is true.** A change that alters a documented rule or design updates that document in the same pull request, and finished plans are deleted.
- **Read current documentation before using a library, SDK or API** (Context7 or the vendor's docs), not remembered behaviour.
- **Explain to the owner as to a product manager:** the everyday picture and what it means for users first, technical terms named and briefly explained beside it. One step at a time; one next step when asked what comes next. Never put a secret in a command's output.
- **Plan before starting (sort work into parallel, in order, and Mac).** When a plan is chosen, list its tasks and mark each one. *Parallel:* it needs no result from another task, and it changes no file or database table that another running task changes; start all of these at once, each in its own thread or session. *In order:* it needs another task's result, or it touches the same files or tables; start it only when that task has merged. *Local machine:* it needs the owner's computer (local checks, browser walk-throughs, migrations); these run one at a time, in the order they become ready, and never stop cloud work from going ahead. Only one database change is in flight at a time. Start a new thread only when it has at least one pull request of work. Before starting, post the list with its marks in one message (the owner, 28 November 2026).
- **Check before asking.** Before asking the owner any product question, search project memory, the conversation so far, and the owner's saved history (such as Supermemory) for anything already said that answers it, even in different words. If earlier answers exist, use the newest one, checked by date, and say where it came from. Ask only what is still open, and say what the sources already show (the owner, 28 November 2026).

### Where this repository's own rules are stricter (they win over the block above)

- Reviewer strength: for a sensitive change, `docs/code-review.md` starts the second reviewer on `--model opus --effort xhigh`, never weaker. That command keeps its extra high effort; the block's "effort never goes above high" and "Sonnet 5.5 for routine review" do not lower it.
- Merging: after three rounds a finding goes to Harsh, and any finding stops a merge. The "after four reviews, a rare corner case becomes an issue" line above does not apply here (Harsh, 2026-11-14: "Never loosen a merge rule or an approval this repository already has."). `swift build` and `swift test` must also pass before a merge.
- Size: a pull request stays well under 1,000 changed lines, and a combined one up to about 400 changed lines and 15 files; both limits hold.
- Memory searches ("Check before asking"): search Supermemory only in the namespace `finance_platform_main`, and read no other space unless Harsh asks in the current conversation (see "Memory rules").
- Issues: every problem found becomes an issue, as the block says. The `docs/code-review.md` list (a leak, a password, a money error) is the minimum that always gets an issue, not a limit.
- Self-check: the block's check with `/code-review high` before opening a pull request applies outside a project too; it is stricter than "no separate self-check" in the steps above and in `docs/code-review.md`.

## Code review

The review rules are `docs/code-review.md`: when a review runs, who reviews in each place Claude Code works, what a reviewer may report, the reviewer's steps and the proof a merge needs. It is imported here so that every session, every reviewer and the `/code-review` command read it in full:

@docs/code-review.md
