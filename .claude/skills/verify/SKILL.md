---
name: verify
description: Check a change to The Sahrawat Portfolio (TSP) end to end. Use before each commit for the light check, and once before merging for a screen change, in the running Mac app.
---

# Verify a TSP change

Two checks. The light one runs before every commit. The full one runs once, before merging, and only for a change to
what a screen shows or does.

## Before every commit (light)

1. `git config core.hooksPath` prints `.githooks`. If it prints nothing, run `git config core.hooksPath .githooks`: the
   guard then reads each commit's files and message, before anything becomes public.
2. Swift code changed, on the Mac: `swift build`, then `swift test --filter <test class>` for the tests beside the
   change. The whole of `swift test` is GitHub's job on the pull request.
3. Swift code changed, in a cloud thread: nothing here can build it (Linux, no SwiftUI). GitHub's Mac runs
   `swift build` and `swift test` once the pull request is open; a pushed branch with no pull request gets no run.
4. A file in `scripts/`, `.githooks/` or `.github/workflows/` changed: run the three `scripts/test-*.sh`.

A change to documents alone needs only step 1.

## Before merging a screen change (full, on the Mac)

A cloud thread opens a Remote Control session for this; its brief starts "Finance platform, Thread " and the thread's
name. GitHub's machines cannot stand in for it.

1. Start the app on the family's own figures, in a fresh throwaway folder, never the real data folder:

   ```bash
   swift build && TSP_DATA_DIR="$(mktemp -d /tmp/tsp-check-XXXX)" TSP_DEMO=1 \
     TSP_FAMILY_FILE="$HOME/Desktop/Financial Management/Finance_docs/family-for-app-checks.json" \
     TSP_SNAPSHOT_DIR=/tmp/tsp-shots "$(swift build --show-bin-path)/TSPApp"
   ```

   With `TSP_SNAPSHOT_DIR` the app photographs its screens and quits. Leave it out to press buttons and fill in forms.
   `TSP_DEMO=1` skips Touch ID in the throwaway folder. The assistant, its note check and the news are stand-ins there
   and no file is read, so a check never calls Claude or spends anything.
2. Look at every changed screen at full and narrow width, for Everyone and for one person: run the photographs again
   with `TSP_SNAPSHOT_WIDTH=1100`, and with `TSP_SNAPSHOT_PERSON=2` for the second person.
3. Press the buttons and fill in the forms the change touches, then check what was saved. A debug run can click and
   type inside the app's own window, which needs no screen-recording or accessibility permission.
4. In the pull request, say in words what you did and saw: no amounts, no account numbers, no screenshots. The
   family's figures and the photographs stay on the Mac.

Harsh is asked to look only for matters of taste, never to find bugs.

### The family file

It is made from the family's papers and kept only on the Mac. What the papers don't show yet (property, gold, shares
and funds, some balances) is made up in it and says so. When a check needs more, add it there, marked made up.

### When to use the made-up sample family instead

`TSP_DEMO=1` without `TSP_FAMILY_FILE` opens the sample family. Use it only for:

- the sample family itself;
- reading files and mail, because its stand-in reader and mailboxes know only its own made-up papers and emails;
- the photograph scenes written for it: `TSP_SNAPSHOT_MEMORY`, `TSP_SNAPSHOT_WHY`, `TSP_SNAPSHOT_ASK` and
  `TSP_SNAPSHOT_SWITCH`, each set to 1.
