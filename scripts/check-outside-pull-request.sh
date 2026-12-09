#!/usr/bin/env bash
# Does a pull request change the files that make a Claude session or git run
# commands on the machine that checks it out, or that set the rules?
#
#   scripts/check-outside-pull-request.sh <base commit> <pull request commit>
#
# Exit 0: none of those files change, so a cloud session may check the commit out.
# Exit 1: some do (the paths are listed), so no session checks it out, builds or runs it.
# Any other exit means the check could not run: treat it as exit 1.
#
# Run it from a checkout of main: it reads the pull request's commit as data only,
# with git diff, and never checks it out. GitHub's "Outside pull requests" job runs it
# on every pull request from a fork; CLAUDE.md asks sessions to run it before they
# check out a fork's commit (issue #99).
set -euo pipefail

if [ $# -ne 2 ]; then
  echo "Use: scripts/check-outside-pull-request.sh <base commit> <pull request commit>" >&2
  exit 2
fi
base="$1"; head="$2"

# Claude Code's settings, hooks, skills, agents and rules files, in any folder
# (it also reads a CLAUDE.md, CLAUDE.local.md or .claude/ folder below the top
# once it works there); its project MCP servers (.mcp.json, commands it starts);
# git's hooks; the checks and scripts; Swift's package files (a package plugin
# runs code while building); the shared rules files. Matched in any case, because
# the Mac's disk ignores case: a fork's ".Claude/settings.json" lands in
# ".claude/" there. Names travel NUL-separated (git's -z), so none is quoted.
protected='(^|/)\.claude/|(^|/)CLAUDE(\.local)?\.md$|(^|/)\.mcp\.json$|^\.githooks/|^\.github/|^\.swiftpm/|^scripts/|^Package\.swift$|^Package\.resolved$|^Package@|^docs/working-rules\.md$|^docs/code-review\.md$|^\.gitignore$|^\.gitattributes$|^\.gitmodules$'

from="$(git merge-base "$base" "$head")"
hits="$(git diff --no-renames --name-only -z "$from" "$head" \
  | PROTECTED="$protected" perl -0ne 'chomp; next unless length; if (/$ENV{PROTECTED}/i) { s/[\x00-\x1f\x7f]/?/g; print "$_\n" }')"

if [ -n "$hits" ]; then
  echo "This pull request changes files that run commands on the machine that checks it out, or that set the rules:"
  printf '%s\n' "$hits" | sed 's/^/  /'
  echo "No session checks it out, builds it or runs it, on the Mac or in the cloud. Harsh decides what happens to it."
  exit 1
fi
echo "No Claude settings, hooks, checks, scripts, package or rules files change."
echo "A cloud session may check it out. On the Mac a fork's pull request is still never checked out, built or run."
