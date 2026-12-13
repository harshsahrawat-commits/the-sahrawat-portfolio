#!/usr/bin/env bash
# Test that the morning run is still set up: the schedule sits in its own workflow file
# (so GitHub's 60-day switch-off of quiet scheduled workflows cannot stop the required
# pull request checks), it fires at 7:00 AM IST, it calls "Checks", and "Checks" is
# callable, has no schedule of its own and gives a run that is not a pull request or a
# push a concurrency group of its own. Run in GitHub's "Outside pull requests leave
# Mac and rules files alone" job. Reads the files as text only.
set -uo pipefail
top="$(git rev-parse --show-toplevel)"
morning="$top/.github/workflows/morning-run.yml"
checks="$top/.github/workflows/checks.yml"
failures=0
need() { # need <file> <fixed text> <what it means>
  if ! grep -qF -- "$2" "$1"; then echo "FAILED: $3"; failures=$((failures+1)); else echo "ok: $3"; fi
}
refuse() { # refuse <file> <regex> <what it means>
  if grep -qE -- "$2" "$1"; then echo "FAILED: $3"; failures=$((failures+1)); else echo "ok: $3"; fi
}
[ -f "$morning" ] || { echo "FAILED: $morning is missing"; exit 1; }
need "$morning" 'cron: "30 1 * * *"' "the morning run fires at 7:00 AM IST (01:30 UTC)"
need "$morning" 'uses: ./.github/workflows/checks.yml' "the morning run calls Checks"
need "$morning" 'workflow_dispatch:' "the morning run can be started by hand"
need "$checks" 'workflow_call:' "Checks can be called by the morning run"
refuse "$checks" '^[[:space:]]*schedule:' "Checks has no schedule of its own (a schedule there could switch off the required checks)"
need "$checks" 'github.run_id' "a run that is not a pull request or a push gets a concurrency group of its own"
need "$checks" "cancel-in-progress: \${{ github.event_name == 'pull_request' }}" "only pull request runs are ever cancelled"
[ $failures -eq 0 ] || { echo "$failures check(s) of the morning run failed"; exit 1; }
echo "The morning run is set up as described."
