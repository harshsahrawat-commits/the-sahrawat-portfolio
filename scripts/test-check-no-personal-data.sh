#!/usr/bin/env bash
# Tests for scripts/check-no-personal-data.sh, run in GitHub's "No personal data in git" job.
# Each case builds a throwaway git repository holding a copy of the guard and the
# made-up list, commits made-up data, and checks that the guard stops it (or lets
# it through), and that the guard's output never contains the value.
# The values are glued together at run time, so this file itself holds none of them.
set -uo pipefail
top="$(git rev-parse --show-toplevel)"
failures=0
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fresh() {
  rm -rf "$work/r"; mkdir -p "$work/r/scripts" "$work/r/Sources"
  cp "$top/scripts/check-no-personal-data.sh" "$top/scripts/check-no-personal-data.pl" "$top/scripts/made-up-values.txt" "$work/r/scripts/"
  cp "$top/.gitignore" "$work/r/"
  mkdir -p "$work/r/Sources/TSPApp/Resources/Fonts"
  printf 'font\0bytes' > "$work/r/Sources/TSPApp/Resources/Fonts/BricolageGrotesque.ttf"
  echo 'let ok = "nothing personal here"' > "$work/r/Sources/Main.swift"
  ( cd "$work/r" && git init -q && git config user.email t@example.com && git config user.name t \
      && git add -A && git commit -qm base )
}

guard() { ( cd "$work/r" && scripts/check-no-personal-data.sh "$@" ) > "$work/out" 2>&1; }

expect() { # expect <stop|pass> <name> <value-or-empty> [guard args]
  local want="$1" name="$2" value="$3"; shift 3
  guard "$@"; local rc=$?
  if [ "$want" = stop ] && [ $rc -eq 0 ]; then echo "FAILED: $name was let through"; failures=$((failures+1)); return; fi
  if [ "$want" = pass ] && [ $rc -ne 0 ]; then echo "FAILED: $name was stopped:"; sed 's/^/    /' "$work/out"; failures=$((failures+1)); return; fi
  if [ -n "$value" ] && grep -qF -- "$value" "$work/out"; then echo "FAILED: $name: the output shows the value"; failures=$((failures+1)); return; fi
  echo "ok: $name"
}

commit_text() { # commit_text <path> <text>
  ( cd "$work/r" && mkdir -p "$(dirname "$1")" && printf '%s\n' "$2" > "$1" && git add -f "$1" && git commit -qm "add $1" )
}

# Made-up values, glued at run time.
pan="KLMNO""4321P"
acct="50100""99988""8877"
aadhaar="2345 ""6789 0123"
card="4532 0151 ""1283 0366"
phone="98111 ""22334"
mail="ravi.kumar""@""gmail.com"

cases=(
  "a PAN|let p = \"$pan\""
  "a PAN in lower case|let p = \"$(echo "$pan" | tr 'A-Z' 'a-z')\""
  "a PAN joined to an underscore|let pan_$pan = 1"
  "a PAN followed by a date of birth|${pan}15081990"
  "a long account number|A/c $acct"
  "an account number joined to letters|AC$acct"
  "a 19-digit number|loan 1234567""8901""23456789"
  "an account number split by hyphens|5010-0234-""5678-91"
  "an Aadhaar number with spaces|$aadhaar"
  "an Aadhaar number with hyphens|2345-""6789-0123"
  "a card number|$card"
  "a mobile number|call $phone"
  "a mobile number with a hyphen|call 98111-""22334"
  "a mobile number with +91|call +91 ""9811""1 22334"
  "a mobile number in groups of 4, 3 and 3|call 9811 ""122 334"
  "a personal email|mail $mail"
  "a personal email in capitals|EMAIL : $(echo "$mail" | tr 'a-z' 'A-Z')"
  "a personal email in mixed case|Ravi.Kumar""@""Gmail.com"
)
for c in "${cases[@]}"; do
  name="${c%%|*}"; text="${c#*|}"
  fresh; commit_text "Sources/Note.swift" "$text"
  expect stop "$name (whole repository)" "$text"
  expect stop "$name (GitHub's check of every commit)" "$text" --commits HEAD~1..HEAD
done

# Files.
fresh; commit_text "statement.pdf" "%PDF made up"; expect stop "a PDF" ""
fresh; commit_text "Tests/TSPCoreTests/Fixtures/statement.pdf" "%PDF made up"; expect stop "a PDF among the test fixtures" ""
for ext in docx numbers webp gif heic zip; do
  fresh; commit_text "papers/file.$ext" "made up"; expect stop "a .$ext file" ""
done
fresh; ( cd "$work/r" && printf 'made\0up' > notes.bin && git add notes.bin && git commit -qm bin ); expect stop "a binary file" ""
fresh; ( cd "$work/r" && printf 'P\0A\0N\0' > utf16.txt && git add utf16.txt && git commit -qm u ); expect stop "a UTF-16 text file" ""
fresh; ( cd "$work/r" && mkdir -p Finance_docs && echo x > Finance_docs/a.txt && git add -f Finance_docs/a.txt && git commit -qm f ); expect stop "a file in Finance_docs" ""
fresh; commit_text "Tests/notes-$acct.txt" "nothing"; expect stop "a number in a file name" "$acct"
fresh; commit_text ".env" "X=1"; expect stop "a .env file" ""

# A value added in one commit and removed in the next.
fresh; commit_text "Sources/Note.swift" "let p = \"$pan\""; commit_text "Sources/Note.swift" "let p = \"\""
expect pass "a value removed later, whole repository (today's files are clean)" "$pan"
expect stop "a value removed later, GitHub's check of every commit" "$pan" --commits HEAD~2..HEAD

# The pre-commit hook: staged files only, type changes included.
fresh; ( cd "$work/r" && printf 'let p = "%s"\n' "$pan" > Sources/Staged.swift && git add Sources/Staged.swift )
expect stop "a staged PAN (pre-commit hook)" "$pan" --staged
fresh; ( cd "$work/r" && ln -s Main.swift Sources/Link.swift && git add Sources/Link.swift && git commit -qm link \
         && rm Sources/Link.swift && printf 'let p = "%s"\n' "$pan" > Sources/Link.swift && git add Sources/Link.swift )
expect stop "a link replaced by a file holding a PAN (pre-commit hook)" "$pan" --staged

# File names git would print in quotes: each is still read.
for name in 'notes "copy".swift' 'back\slash.swift' "$(printf 'tab\there.swift')"; do
  fresh; commit_text "Sources/$name" "let p = \"$pan\""
  expect stop "a PAN in a file whose name git quotes ($(printf '%s' "$name" | tr '\t' ' '))" "$pan"
  expect stop "the same, GitHub's check of every commit" "$pan" --commits HEAD~1..HEAD
  fresh; ( cd "$work/r" && printf 'let p = "%s"\n' "$pan" > "Sources/$name" && git add "Sources/$name" )
  expect stop "the same, staged (pre-commit hook)" "$pan" --staged
done
fresh; commit_text "documents/Rèçu.txt" "made up"; expect stop "an accented file name in a folder .gitignore keeps out" ""

# Anything the guard cannot read stops it.
fresh; expect stop "a range of commits that does not exist" "" --commits "$(printf '%040d' 1)..HEAD"
fresh; ( cd "$work/r" && git update-index --add --cacheinfo "160000,$(git rev-parse HEAD),linked" && git commit -qm link )
expect stop "an entry git cannot show as a file" ""

# Commit messages.
fresh; ( cd "$work/r" && echo 'let b = 2' > Sources/B.swift && git add Sources/B.swift && git commit -qm "Fix reading for PAN $pan" )
expect pass "a PAN in a commit message, whole repository (files are clean)" "$pan"
expect stop "a PAN in a commit message, GitHub's check of every commit" "$pan" --commits HEAD~1..HEAD
printf 'Read the statement\n\nAccount %s\n' "$acct" > "$work/msg"
expect stop "an account number in a message about to be saved (commit-msg hook)" "$acct" --message "$work/msg"
printf 'Read the statement\n# Account %s on a line that starts with #\n' "$acct" > "$work/msg"
expect stop "a number on a '#' line of a message (git keeps it with -m or -F)" "$acct" --message "$work/msg"
fresh; ( cd "$work/r" && echo 'let e = 5' > Sources/E.swift && git add Sources/E.swift && git commit -qm "Fix reading" -m "#42 account $acct" )
expect stop "a number on a '#' line of a saved message, GitHub's check of every commit" "$acct" --commits HEAD~1..HEAD

# Not personal: full commit ids and GitHub's private-email addresses in messages.
sha="$(printf 'e%039d' 7)"
bot="36589""6282""+claude-rules-sync-harsh[bot]@users.noreply.github.com"
fresh; ( cd "$work/r" && echo 'let f = 6' > Sources/F.swift && git add Sources/F.swift \
         && git commit -qm "Revert \"Add F\"" -m "This reverts commit $sha." -m "Co-authored-by: robot <$bot>" )
expect pass "a revert's full commit id and a robot's private-email address" "" --commits HEAD~1..HEAD

# The hooks, through a real git commit.
fresh; ( cd "$work/r" && mkdir -p .githooks && cp "$top/.githooks/pre-commit" "$top/.githooks/commit-msg" .githooks/ \
         && git config core.hooksPath .githooks )
if ( cd "$work/r" && echo 'let c = 3' > Sources/C.swift && git add Sources/C.swift && git commit -qm "PAN $pan" ) > "$work/out" 2>&1; then
  echo "FAILED: the commit-msg hook let a PAN in a message through"; failures=$((failures+1))
elif grep -qF -- "$pan" "$work/out"; then echo "FAILED: the commit-msg hook showed the value"; failures=$((failures+1))
else echo "ok: the commit-msg hook stops a PAN in a message"; fi
if ( cd "$work/r" && echo 'let g = 7' > Sources/G.swift && git add Sources/G.swift && git commit -qm "Fix reading" -m "#42 account $acct" ) > "$work/out" 2>&1; then
  echo "FAILED: the commit-msg hook let a number on a '#' line through"; failures=$((failures+1))
else echo "ok: the commit-msg hook stops a number on a '#' line of a -m message"; fi
if ( cd "$work/r" && printf 'let p = "%s"\n' "$pan" > Sources/D.swift && git add Sources/D.swift && git commit -qm "Add D" ) > "$work/out" 2>&1; then
  echo "FAILED: the pre-commit hook let a PAN through"; failures=$((failures+1))
else echo "ok: the pre-commit hook stops a PAN in a file"; fi

# Made-up values on the list pass, in any case or spacing, and at the end of a sentence.
fresh; commit_text "Sources/Ok.swift" "PAN ABCPS1234K, abcps1234k; mail mother@gmail.com. MOTHER@GMAIL.COM; call 98765 43210 or 98765-43210 or 9876543210"
expect pass "made-up values from the list" ""
expect pass "made-up values from the list (every commit)" "" --commits HEAD~1..HEAD
fresh; expect pass "a clean repository with the app's font" ""

echo
if [ "$failures" -ne 0 ]; then echo "$failures guard test(s) failed."; exit 1; fi
echo "All guard tests passed."
