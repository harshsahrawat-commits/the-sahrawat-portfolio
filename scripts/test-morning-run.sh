#!/usr/bin/env bash
# Test that the morning run is still set up: the schedule sits in its own workflow file
# (so GitHub's 60-day switch-off of quiet scheduled workflows cannot stop the required
# pull request checks), it fires at 7:00 AM IST, it calls "Checks", and "Checks" is
# callable, has no schedule of its own and gives a run that is not a pull request or a
# push a concurrency group of its own. Run in GitHub's "Outside pull requests leave
# Mac and rules files alone" job. Reads the files as text only. Comments are dropped
# first and each line is matched whole, with its indentation, so a line that is
# commented out (the usual way to pause a schedule) or moved does not count.
set -uo pipefail
top="$(git rev-parse --show-toplevel)"
morning="$top/.github/workflows/morning-run.yml"
checks="$top/.github/workflows/checks.yml"
failures=0
# The live text of a file (comments and empty lines dropped) is kept in a variable and
# matched there, so no pipe is cut short by grep -q (which pipefail would turn into a
# random failure once a file grows).
live() { sed -e 's/[[:space:]]*#.*$//' "$1" | grep -v '^[[:space:]]*$'; }
has_line() { printf '%s\n' "$1" | grep -Fx -- "$2" > /dev/null; }
need() { # need <file> <whole line, as written> <what it means>
  local text; text="$(live "$1")"
  if has_line "$text" "$2"; then echo "ok: $3"; else echo "FAILED: $3"; failures=$((failures+1)); fi
}
refuse() { # refuse <file> <key, at any indentation and with anything after it> <what it means>
  local text; text="$(live "$1")"
  if printf '%s\n' "$text" | grep -E -- "^[[:space:]]*$2[[:space:]]*:" > /dev/null; then echo "FAILED: $3"; failures=$((failures+1)); else echo "ok: $3"; fi
}
[ -f "$morning" ] || { echo "FAILED: $morning is missing"; exit 1; }
need "$morning" '  schedule:' "the morning run has a schedule"
need "$morning" '    - cron: "30 1 * * *"' "the morning run fires at 7:00 AM IST (01:30 UTC)"
need "$morning" '  workflow_dispatch:' "the morning run can be started by hand"
need "$morning" '    uses: ./.github/workflows/checks.yml' "the morning run calls Checks"
need "$checks" '  workflow_call:' "Checks can be called by the morning run"
refuse "$checks" 'schedule' "Checks has no schedule of its own (a schedule there could switch off the required checks)"
need "$checks" "  group: checks-\${{ github.event_name == 'pull_request' && github.ref || (github.event_name == 'push' && github.sha) || github.run_id }}" "a run that is not a pull request or a push gets a concurrency group of its own"
need "$checks" "  cancel-in-progress: \${{ github.event_name == 'pull_request' }}" "only pull request runs are ever cancelled"
[ $failures -eq 0 ] || { echo "$failures check(s) of the morning run failed"; exit 1; }
echo "The morning run is set up as described."
