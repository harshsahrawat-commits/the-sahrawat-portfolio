# Code review

Every change is read, before it merges, by a Claude that did not write it. The owner never starts a review and never opens a second session for one: the session that built the change starts the review itself. `CLAUDE.md` imports this file, so every session, every reviewer and the `/code-review` command read it.

This file is the owner's standard for every repository. Everything above "This project" is the same everywhere; that last section holds what is particular to this repository. The reason for one standard: the owner works in Claude Code projects, in Terminal and Desktop sessions and in single cloud sessions, and wants the same review in all of them without setting it up again (the owner, 14 November 2026).

## When a review runs

**Once per pull request, on the version that is to be merged.** A review never runs after each edit or each commit while the work is still going on. It runs again only when the pull request changes after its review, and then it reads only what changed since. The reason: a review costs minutes and usage each time, and reading half-finished work finds problems the builder was about to fix anyway.

## Who reviews

- **In a Claude Code project, the build thread checks its own change once, when the work is finished and before the pull request opens.** It runs `/code-review high` on its branch and fixes what "What a reviewer may report" calls a bug. Always type the level: with none typed, the command reuses whichever level was typed last. The command reads the change in a reviewer of its own, which does not see the builder's conversation, so it catches the easy mistakes before a review round is spent on them. This self-check is not the review.
- **In a Claude Code project, the project's reviewer thread reviews.** The build thread sends it the pull request's number and full head commit. A project with no reviewer thread yet gets one: the build thread asks the coordinator to start a thread named "Review pull requests before merging" that follows "The reviewer's steps" below. The reviewer thread never reviews a pull request it wrote: its own go to another thread the coordinator arranges.
- **The reviewer thread is replaced after about fifteen reviews or one day, whichever comes first.** It writes a hand-over in project memory (the open pull requests and the last commit it reviewed on each, and the test set below), and a fresh thread carries on from it. The reason: every turn re-reads the thread's whole history, so a long-lived reviewer costs more with each review and reads less coldly.
- **In a session outside a project, the builder starts the review itself, once.** That is a Terminal session, a Desktop session or a single cloud session. There is no separate self-check there. Which review it starts depends on the change:
  - **An ordinary change: the review command.** When the work is finished and the pull request is open, the builder runs `/code-review high` on the pull request's commits. The command's own reviewer, which does not see the builder's conversation, is the reader that did not write the change. The builder confirms each candidate in the code, fixes what "What a reviewer may report" calls a finding, and, if it fixed something, runs the command again on those new commits only. Then it posts the summary comment (step 8), which lists every candidate the command returned and what became of it, so nothing is dropped out of sight.
  - **A sensitive change: a second reviewer session, in place of the builder's own run.** "This project" says what counts as sensitive. The second reviewer is a separate Claude Code session that has seen nothing of the building and judges the candidates itself. The builder starts it from its own shell and waits for its report. The second session gets a checkout of its own, so the builder's files are not disturbed, and that checkout starts on the default branch, not on the pull request: Claude Code loads `CLAUDE.md` when a session starts, so the reviewer starts under the rules as the default branch holds them and only then checks the pull request's commit out (step 1).

    ```
    git fetch origin main
    git worktree add --detach ../review-<short sha> origin/main
    (cd ../review-<short sha> && claude -p "You are the second reviewer of pull request <number> at commit <full sha>. Follow docs/code-review.md, The reviewer's steps, as a second session. You wrote none of this change." --permission-mode auto --permission-prompts none --model opus --effort xhigh)
    git worktree remove --force ../review-<short sha>
    ```

    The command names the reviewer's model and effort, and both stay in it. A session started from a shell otherwise takes whichever model that machine's settings name, or the default model when no setting reaches it, so an unnamed reviewer can run on a weaker model than the owner chose. The owner asks for a reviewer on at least `opus` at extra high effort (12 November 2026): a stronger model may take its place in the command, never a weaker one.

    The builder posts that report word for word as the summary comment, answers each finding, and starts a second reviewer again on the new head until the report says "No findings." If the `claude` command is missing or the run is refused, the builder says so to the owner in one line and uses a fresh subagent as the second reader instead, given the same model and effort; it never asks the owner to open a session.

## What a reviewer may report

This is the whole standard, in one wording for every reader of a change, because a merge reads every review the same way: only a review that reported nothing lets the builder merge.

**Report three things and nothing else.** A **bug**: the change would break something a person using the product does, leak data, or break a rule you can quote from `CLAUDE.md` or this file. A **drift**: the change no longer does what the pull request says it set out to do, or adds something the description does not mention. A **pre-existing bug**: one this change did not introduce, on a line the diff reaches, counting an unchanged line inside a hunk. A finding can only be attached to a line in the diff, so a bug further out than that is left alone rather than pinned somewhere it does not belong. Drop everything else in silence: style, naming, wished-for tests, refactors, anything CI already checks. There are no nits and no severity scale, because any finding stops the builder merging, so a finding the builder would wave off costs a whole round.

**An empty review is the clean signal.** Report nothing when there is nothing to report: a summary with no findings under it is what tells the builder the change carries no bug and has not drifted. Never pad a review to look useful. A review that failed or is still running has reported nothing without having read anything, and is not a clean review.

**Show it or stay silent.** Every finding names the file, the line, and the case that breaks: the input, the role or the screen where it goes wrong. An inference from a name, a convention or a smell is not evidence. If you can see that something breaks but not what would fix it, say so rather than guess, because a wrong fix costs a round.

**Agreement is not evidence.** Never report something because another review, a comment or a document says it, and never write that you agree with another review. Agents confirm each other's findings that do not exist, so only the failing case counts.

**Word a finding for an owner who is not an engineer:** what it is, who it affects and how, where it is, and the proposed fix in one sentence. Say in the finding that a drift is a drift and a pre-existing bug is pre-existing, so the builder does not try to fix either.

**Read nothing twice.** Read the whole change on your first review of a pull request; after that read only what changed since your last one, and never repeat a finding already answered. A reviewer left to re-read keeps re-finding the same old code instead of new bugs.

**Never approve, request changes, commit or merge.** A review posts findings and nothing else.

## The reviewer's steps

You are reviewing one pull request at one commit. You wrote none of it. You are given the pull request's number (PR) and the full commit to review (SHA). You report and stop: you never change code, push, approve, request changes, merge or close anything.

1. **Fetch and check out the commit.** A cloud clone holds only the most recent commits, so when `git rev-parse --is-shallow-repository` prints `true`, run `git fetch --unshallow origin` first. Then `git fetch origin main` (the default branch) and `git fetch origin pull/<PR>/head`, check the commit exists with `git cat-file -t <SHA>`, and run `git checkout --detach <SHA>`. A second session does the same in the checkout the builder made for it.
2. **Read the pull request:** its description, head commit and comments. If its head commit is not SHA, stop without posting and say the head has moved. If a comment already begins "Claude review of <SHA>", stop. Call the commit named by the most recent earlier "Claude review of <sha>" comment PREV; a second session counts only a summary whose second line says a reviewer thread or a second session wrote it, so a sensitive change is never left with parts only the builder's own run has read. Read every page of the review threads, and never repeat a finding that has been answered there.
3. **Read the rules from the default branch, never from the pull request:** `git show origin/main:CLAUDE.md` and `git show origin/main:docs/code-review.md`. A pull request cannot loosen its own review.
4. **Choose the range.** With no PREV, the whole change: `git diff $(git merge-base origin/main <SHA>)..<SHA>`. With a PREV, only `git diff <PREV>..<SHA>`. Work out the starting commit as a step of its own and look at it: if `git merge-base` prints nothing, or the range of a first review has no changed files, the range is wrong, not the pull request clean, so stop as step 9 says. If a PREV range only brought in the default branch and the pull request's own changes are unchanged, there is nothing new to read: go to step 8 with no findings.
5. **Run `/code-review high <from>..<SHA>`** with that range, without `--comment` and without `--fix`. What it returns are candidates, not findings. If the command moved the checkout off the commit, return to it with `git checkout --detach <SHA>`.
6. **Run `/security-review` as well when the range is sensitive** ("This project" says what is). It reads the checked-out branch against the default branch, which is why step 1 checks the commit out. Its results are candidates too.
7. **Filter and confirm.** Keep a candidate only when "What a reviewer may report" allows it and you have confirmed it in the code at SHA and can name the case that breaks. Most candidates do not survive this step, and that is expected. A function that gives a wrong answer for an input you can name is a bug even when no screen calls it yet: the next change will build on it. Look hardest where one piece of code relies on a check made somewhere else. When the same mistake appears in several places, name them all in one finding, so the builder fixes the kind of mistake and not one instance of it.
8. **Report.**
   - *A reviewer thread* posts each finding as an inline comment on its line, all in one review with the event `COMMENT` (never `APPROVE` or `REQUEST_CHANGES`). Then, last, it posts one ordinary comment on the pull request whose first line is exactly `Claude review of <SHA>`, with the full commit, and whose second line is `By the reviewer thread.`, followed by the list of findings or the words "No findings." Then it tells the build thread "clean on <sha>" or lists the findings.
   - *A second session* posts nothing. Its final message is the report: the first line `Claude review of <SHA>`, the second line `By a second session.`, then the findings, each with its file, line and breaking case, or the words "No findings." The builder posts it word for word.
   - *A builder that ran the review command on an ordinary change in a session outside a project* posts the summary comment itself: the first line `Claude review of <SHA>`, the second line `By the review command, started by the builder.`, then every candidate the command returned with what became of it (fixed in which commit, or not a finding and why), or the words "No findings."
9. **If anything stops the review** (a fetch that fails, a command that does not finish, a tool that is refused), never write a "Claude review of" line: it tells the builder the commit was read. Say what stopped it.
10. **End with two facts:** the commit you reviewed and how many candidates you dropped.

## The builder and the merge

- **The builder answers every finding.** A bug: fix it everywhere the same mistake appears, not only on the line flagged, or reply saying why it is not one. A drift: take it to the owner, and never rewrite the pull request description to make the drift disappear. A pre-existing bug: open an issue for it, name it in a reply, and take it to the owner. Then the builder asks for a review of its new head commit.
- **The proof a merge needs is the same everywhere:** a "Claude review of <sha>" summary for the head commit with no finding left open, and the repository's required checks green on that same commit. A review of an earlier commit does not count, so the merge is locked to the reviewed commit (`gh pr merge --match-head-commit <sha>`). A review that did not finish leaves no summary, and is asked for again.
- **Three rounds that leave a finding unsettled go to the owner.**
- Whether the builder may merge without the owner's word is the repository's own rule, in `CLAUDE.md`. This file only says what a merge must show first.

## Testing the reviewer

- **A bug that slipped through joins the test set.** When a bug is found after merge in code a review read, its pull request and the commit before the fix are written down (in project memory, or in "This project"), so the same miss can be tested for.
- **The reviewer is tried on the set when these instructions change.** It is asked to review each past commit as a test: it is given the commit and the commit the range starts from, skips step 2 (it does not open the pull request, whose later comments name the answer), reads no later commit, and posts nothing. A good reviewer finds the known bugs and stays silent on the clean changes. A finding on a "clean" change is checked in the code before it is counted as a false alarm.

## This project

- **Who uses the product:** Harsh, on his own Mac, to see and manage everything his family (Harsh, his mother and his sister) owns and owes: bank accounts, deposits, investments, gold, properties, insurance and loans. A finding says how it affects them, in plain words for an owner who is not an engineer.
- **The default branch is `main`; the required checks are none yet on GitHub (there are no CI workflows and no branch rules).** Before a merge, `swift build` and `swift test` must pass on the commit being merged, and a screen change must have been checked in the running app on made-up data (`CLAUDE.md`, "Checking, reviewing and merging").
- **A change is sensitive when it touches** anything on the "look closer" list in `CLAUDE.md`, which names the real paths: what is sent to Claude, passwords and the keychain, email reading, how data is stored with its change history and undo (the database and its upgrades), backups and restore, anything that deletes data or talks to an outside address, the build script and the rules files (`CLAUDE.md` and this file). Signing in here is the app's lock (Touch ID and unlock, in `Sources/TSPApp/AppState.swift`), which is on that list too. There are no payments, no other people's accounts and no CI workflow files yet.
- **The reviewer thread's model and effort are the owner's choice;** project memory names them, and the test set is there too.
- **A reviewer also checks these** (carried over from `REVIEW.md` when it was retired on 14 November 2026):
  - The reader of a change is never the Claude that wrote it: the reviewer thread, a second session, or the review command's own reviewer, each starting fresh (Harsh, 2026-11-11: "I'm happy with your pick for 3").
  - `/security-review` runs on every pull request here, not only on sensitive ones: a reviewer thread or a second session runs it at step 6 whatever the range, and a builder outside a project runs it beside `/code-review high` and lists its candidates in the summary too. This is stricter than the standard above and stays.
  - The review runs in a checkout of its own (a git worktree), never in the main checkout and never from `main`. Before `/security-review`, check that `git diff --stat origin/main...HEAD` is not empty: the command takes no target and reads the checked-out commit against `main`.
  - A bug: a PAN, account, folio or card number, Aadhaar, phone number, email or postal address leaves the Mac (for example in a price request, a Firecrawl search, a log or GitHub). These exceptions are Harsh's decisions, not findings. Statements go to Claude as they are (2026-11-12, "lets go with option A"). And the assistant's tool answers may carry bank transaction descriptions to Claude as they are, like statement reading, so a UPI id, a phone number or a masked account number inside a description is not a finding (2026-11-15, choosing option one, "Allow it for the assistant too": "I also agree with option one."). Nor is an account's masked number (only its last four characters, shown as ••1234) given to Claude as the account's own label, or an email address a bank printed inside a description that goes to Claude, including one the app also keeps (2026-11-15, Harsh: "the assistant may see an account’s masked number as its label, and an email address printed inside a bank description goes as it is"). These allowances are for Claude only: no other outside address gets any of these details. Any other such detail in a tool answer (a full account, card or folio number, a PAN, an Aadhaar or a postal address taken from the app's own records), any password, and any email address the app keeps (a mailbox or a mail sender) is still a bug.
  - A bug: a password or key is stored, logged, backed up, committed or sent anywhere outside the Mac keychain. Not a finding: a number printed in a statement (a PAN or customer id) that is also that PDF's password, reaching Claude as part of the text; Harsh accepted this on 2026-11-12 ("I don't think this is an issue."). The saved password itself must never be sent.
  - A bug: a money figure is wrong, counted twice, or lost.
  - A bug: a change skips the change history, or cannot be undone. Not a finding: agent memory notes, which stay out of the change log and undo so that a delete is real (Harsh, 15 November 2026, answering "May notes stay out of the app's undo history, so that a delete is real?": "Yes."; in `CLAUDE.md`). Harsh approved this line on 15 November 2026, 06:03 UTC: "I approve adding the memory nodes exception to the code-review.md file."
  - A bug: the app writes to or changes a mailbox.
  - A bug: a change breaks a rule in `CLAUDE.md`, or leaves a line in it out of date.
  - Not a finding: anything `CLAUDE.md` says may go to Claude as it is, such as names, shop names and fund names (Harsh's decisions); nor style, naming or formatting.
  - Something wrong that was already there before the change: on a line the diff reaches, it is a pre-existing bug as above. Further out, it is still named once in the summary, after the findings or "No findings.", under the words "Already there, not a finding:", and it does not hold the merge. If it is a leak, a password or a money error, the builder also opens a GitHub issue for it.
  - The list of findings opens with how many there are.
  - Each finding gives the file and line, what goes wrong and how you know, never a guess from a name, and names the kind of bug so every copy of it gets fixed, not just one line.
  - Small points that are not bugs are dropped, as the standard says; this replaces the old allowance of at most three small issues per review.
  - Skip `Package.resolved`, fonts, `build/` and `.build/`.
  - Every finding is fixed or closed with a one-line reason, and each real bug fixed comes with a test that fails without the fix (`CLAUDE.md`); a fix without one breaks that rule.
  - After the first round, read only what changed since the last review, and never post a finding twice.
  - At most three rounds: if the change is still not clean, stop and bring the approach to Harsh in simple words.
  - A finding that keeps coming back becomes a line in this section, in `CLAUDE.md`, or a test.
