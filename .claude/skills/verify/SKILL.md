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

1. Photograph the screens on the family's own figures. Each run gets a fresh throwaway data folder, never the real one,
   and a photograph folder of its own, because every run uses the same file names:

   ```bash
   FAMILY="$HOME/Desktop/Financial Management/Finance_docs/family-for-app-checks.json"
   shots() {  # name, then any extra settings
     local out data
     out="$(mktemp -d "/tmp/tsp-shots-$1-XXXX")" && data="$(mktemp -d /tmp/tsp-check-XXXX)" || return 1; shift
     env TSP_DATA_DIR="$data" TSP_DEMO=1 TSP_FAMILY_FILE="$FAMILY" \
       TSP_SNAPSHOT_DIR="$out" "$@" "$(swift build --show-bin-path)/TSPApp"
     echo "$out: $(ls "$out" | wc -l) photographs"
   }
   swift build && shots full && shots narrow TSP_SNAPSHOT_WIDTH=1100 &&
     shots person2 TSP_SNAPSHOT_PERSON=2 && shots person2-narrow TSP_SNAPSHOT_PERSON=2 TSP_SNAPSHOT_WIDTH=1100
   ```

   If the build fails nothing is photographed: `shots` alone would open the app from the last good build. Zero
   photographs means that run failed, never that it passed. `TSP_DEMO=1` skips Touch ID in the throwaway folder.
   The assistant, its note check and the news are stand-ins there and no file is read, so a check never calls Claude or
   spends anything.
2. Look at every changed screen in all four sets: full and narrow width, for Everyone and for one person.
   Look for the changed part itself, not only for its page. Anything you cannot see in the photographs is opened by
   hand in step 3 and looked at the same four ways: a window they never open (Your Chats), another tab, the part
   further down a scroll, a tile with nothing to show. When the family file has no example of the changed part, add one
   to it, marked made up (below).
3. Start the app once more without `TSP_SNAPSHOT_DIR`, so it stays open. Press the buttons and fill in the forms the
   change touches, then check what was saved. Never leave out `TSP_DATA_DIR`: without it, or with it empty,
   the app opens the real data, so make the folder first and stop if that fails, as `shots` does. A debug run can
   click and type inside the app's own window, which needs no screen-recording or accessibility permission.
4. In the pull request, say in words what you did and saw: no amounts, no account numbers, no screenshots. The
   family's figures and the photographs stay on the Mac.
5. Quit the app, or kill it by its process id if it won't quit. Then remove what the check made, because it shows the
   family's figures without the app's lock. A killed app leaves its database running, so this stops that first and
   removes nothing while one still runs. It clears every earlier check's folders too, so run it only when no other
   check is running:

   ```bash
   db='[p]ostgres .*-D .*/tsp-check-'
   pkill -INT -f "$db"; for i in $(seq 30); do pgrep -f "$db" >/dev/null || break; sleep 1; done
   pgrep -f "$db" || find /tmp/ -maxdepth 1 \( -name 'tsp-shots-*' -o -name 'tsp-check-*' \) -exec rm -rf {} +
   ```

Harsh is asked to look only for matters of taste, never to find bugs.

### The family file

It is made from the family's papers and kept only on the Mac. What the papers don't show yet (property, gold, shares
and funds, some balances) is made up in it and says so. When a check needs more, add it there, marked made up.

### When to use the made-up sample family instead

```bash
swift build && data="$(mktemp -d /tmp/tsp-check-XXXX)" &&
  TSP_DATA_DIR="$data" TSP_DEMO=1 "$(swift build --show-bin-path)/TSPApp"
```

`TSP_DATA_DIR` is needed here too: without it `TSP_DEMO` is ignored and the app opens the real data. Use it only for:

- the sample family itself;
- reading files and mail, because its stand-in reader and mailboxes know only its own made-up papers and emails;
- an uploaded file waiting for Sunday's reading, because the family file cannot hold uploaded files: the ordinary
  photograph set on the sample family shows it in `upload-waiting.png`;
- the photograph scenes written for it: `TSP_SNAPSHOT_MEMORY`, `TSP_SNAPSHOT_WHY`, `TSP_SNAPSHOT_ASK` and
  `TSP_SNAPSHOT_SWITCH`, one at a time, set to 1 together with a `TSP_SNAPSHOT_DIR`. `TSP_SNAPSHOT_SWITCH` runs with
  `TSP_DEMO=0`: it turns the sample family on and off, and with `TSP_DEMO=1` the family is on from the start.
  It passes when `switch-1-sample.png` shows the sample family and `switch-2-real.png` an empty app. The app then stays
  open and won't quit (issue #172): kill that one process by its id, then clean up as step 5 above says.

## What passing looks like

- Light: the guard says "No personal files or personal numbers found.", and the tests that were run pass.
- Full: every changed screen reads right full and narrow, for Everyone and for one person, photographed or by hand,
  and what was saved is what was typed.
- A check that could not run (no Mac, for example) is reported as not run, never as passed.
