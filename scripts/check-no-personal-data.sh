#!/usr/bin/env bash
# Guard for a public repository. It fails when git holds:
#   - a file .gitignore keeps out, or a file whose kind is a paper, a spreadsheet,
#     a photo, a saved email, an archive, a database or a key;
#   - a file it cannot read as text (binary or UTF-16), except the app's font,
#     or any file it cannot read at all;
#   - text, a file name or a commit message shaped like a PAN, Aadhaar, card,
#     account or phone number or a personal webmail address that is not on the
#     made-up list scripts/made-up-values.txt (written with spaces, hyphens or
#     another case too).
#
#   scripts/check-no-personal-data.sh                  every file in git's index
#   scripts/check-no-personal-data.sh --staged         what is about to be committed (the pre-commit hook)
#   scripts/check-no-personal-data.sh --message FILE   a commit message before it is saved (the commit-msg hook)
#   scripts/check-no-personal-data.sh --commits A..B   every file each commit in the range adds or changes,
#                                                      and each commit's message (GitHub's check: a value
#                                                      added and removed later still fails)
#
# It reads what git holds, never the working folder, and it never prints a
# value it finds, not even part of one: only the place and the kind, so a real
# number caught here never reaches a public log. File names travel NUL-separated
# (git's -z), so no name is ever quoted, changed or skipped. Anything it cannot
# read stops it: it never reports clean for something it did not check.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cd "$(git rev-parse --show-toplevel)"

case "${1:-}" in
  ""|--staged) ;;
  --commits|--message) [ -n "${2:-}" ] || { echo "usage: $0 $1 <${1#--}>"; exit 2; } ;;
  *) echo "usage: $0 [--staged | --message FILE | --commits A..B]"; exit 2 ;;
esac

if ! perl "$here/check-no-personal-data.pl" "${1:-}" "${2:-}"; then
  cat <<EOF

Stopped: this looks like personal data, or something the guard could not read.
If it is a made-up value for a test, add it to scripts/made-up-values.txt.
Deleting it in a new commit is not enough: git keeps every commit, and a pushed one stays public.
If it was never pushed, take it out of the commit itself (amend the commit, or rebuild the branch without it).
If it was pushed, stop and tell Harsh at once.
EOF
  exit 1
fi
echo "No personal files or personal numbers found."
