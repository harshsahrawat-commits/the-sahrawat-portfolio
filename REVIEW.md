# Review rules for TSP

Read this before reviewing or merging a pull request. The "look closer" list is in CLAUDE.md.

## Who reviews, and how deep

Harsh, 2026-11-11: "I'm happy with your pick for 3".

- Never the Claude that wrote the change. The review runs in a fresh session.
- Routine change: `/code-review medium`, then `/security-review`.
- Change that touches the "look closer" list: a separate review thread runs `/code-review high`, reads the change against this file, then runs `/security-review`.
- Run `/security-review` from a separate checkout of the pull request's branch (a git worktree), never from main. It takes no target and reviews the current branch's changes against main, so first check that `git diff --stat origin/main...HEAD` is not empty.

## Report as Important

- A PAN, account, folio or card number, Aadhaar, phone number, email or postal address leaves the Mac for anywhere other than Claude reading a statement (for example in a price request, a Firecrawl search, a log or GitHub). Statements going to Claude as they are is Harsh's decision (2026-11-12, "lets go with option A").
- A password or key is stored, logged, backed up, committed or sent anywhere outside the Mac keychain. Not a finding: a number printed in a statement (a PAN or customer id) that is also that PDF's password reaching Claude as part of the text; Harsh accepted this on 2026-11-12 ("I don't think this is an issue."). The saved password value itself must never be sent.
- A money figure is wrong, counted twice, or lost.
- A change skips the change history, or cannot be undone.
- The app writes to or changes a mailbox.
- A change breaks a rule in CLAUDE.md, or makes a line in it out of date.

## Not a finding

- Anything CLAUDE.md says may go to Claude as it is, such as names, shop names and fund names (Harsh's decisions).
- Style, naming or formatting.
- A problem the change did not cause: mention it once, marked "already there", and do not hold the merge for it. If it is Important (a leak, a password, or a money error), also open a GitHub issue for it.

## How to report

- Start with the number of findings. If there is nothing to fix, say so plainly.
- For each finding: the file and line, what goes wrong, and how you know. No guesses from a name.
- Name the kind of bug, so every copy of it gets fixed, not just one line.
- At most three small issues per review.
- Skip `Package.resolved`, fonts, `build/` and `.build/`.

## Rounds

- Every finding is fixed, or closed with a one-line reason.
- Each real bug gets a test that fails before the fix.
- After the first round, look only at what changed since the last review. Never post a finding twice.
- At most three rounds. If the change is still not clean, stop and bring the approach to Harsh in simple words.
- A finding that keeps coming back becomes a line in this file, in CLAUDE.md, or a test.

## Merging

Harsh, 2026-11-13: "Claude merges its own pull requests without asking me each time, once the separate review is clean and the tests pass, merging only the exact version that was reviewed."

1. Bring the branch up to date with main and run `swift test` again. All tests must pass.
2. Once the separate review is clean, and for a screen change the check in the running app is done (CLAUDE.md, step 3), the Claude that opened the pull request merges it with a merge commit (not squash), pinned to the exact version the reviewer checked: `gh pr merge <number> --merge --match-head-commit <sha>`. If anything changed after the review, the reviewer looks again first. If the Mac's permission check refuses the merge, do not work around it: tell Harsh what it asks for.
3. Then tell Harsh in simple words what went in. For a change on the "look closer" list, also say which item it touches, what the review found and fixed, and what the checks could miss. For a change to how data is stored, remind Harsh to press "Back up now" before the new build is installed, once a backup is set up.
4. After merging, the installed app is rebuilt with `scripts/build-app.sh`, but only once Harsh has been told, has quit the app and is at the screen: a new build can show keychain boxes that only Harsh answers (see the README). Until then, say the rebuild is waiting. If something breaks, undo the merge with `git revert -m 1 <merge commit>` in a new pull request, then fix forward.
