#!/usr/bin/env bash
# Guard for a public repository: fails when git holds a file that looks like a
# personal paper or secret, or text shaped like a PAN, Aadhaar, card, account
# or phone number or a personal webmail address that is not on the list of
# made-up values (scripts/made-up-values.txt).
#
#   scripts/check-no-personal-data.sh            checks every tracked file
#   scripts/check-no-personal-data.sh --staged   checks what is about to be committed (the pre-commit hook)
#
# It never prints a value it finds, not even part of one, only the file, the
# line and the kind, so a real number caught here never reaches a public log. A new made-up value
# for a test goes on scripts/made-up-values.txt, where a reviewer sees it.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

mode="${1:-all}"
allow="scripts/made-up-values.txt"
fail=0

# Everything is read from git's index (what is committed, or about to be), never
# from the working folder, and file names are listed unquoted.
if [ "$mode" = "--staged" ]; then
  files() { git -c core.quotePath=false diff --cached --name-only --diff-filter=ACMR; }
else
  files() { git -c core.quotePath=false ls-files; }
fi
allowed="$(git show ":$allow" 2>/dev/null || cat "$allow")"

# 1. Files that .gitignore keeps out, or whose kind is a personal paper, a data
#    export or a key. Only a made-up .csv under Tests/*/Fixtures/ may be in git,
#    as .gitignore says.
ignored="$(files | git check-ignore --no-index --stdin || true)"
if [ -n "$ignored" ]; then
  echo "Files that .gitignore keeps out are in git:"; echo "$ignored"; fail=1
fi
kinds='\.(pdf|xlsx|xls|csv|html?|jpe?g|png|heic|tiff?|eml|msg|mbox|zip|sqlite|db|dump|dmg|p12|key|pem|cer|mobileprovision|keychain(-db)?)$|(^|/)\.env(\.|$)|^finance_docs/'
bad_files="$(files | grep -iE "$kinds" | grep -viE '^Tests/.*/Fixtures/.*\.csv$' || true)"
if [ -n "$bad_files" ]; then
  echo "Files that look like personal papers, data or keys are in git:"; echo "$bad_files"; fail=1
fi

# 2. Number- and address-shaped text in every text file (perl, so the same
#    patterns work on macOS and on GitHub's Linux machines). The two shared
#    rules copies, the made-up list itself and Package.resolved are left out:
#    they hold no data.
skip='^(docs/working-rules\.md|docs/code-review\.md|scripts/made-up-values\.txt|Package\.resolved)$'
while IFS= read -r f; do
  [ -z "$f" ] && continue
  if echo "$f" | grep -qE "$skip"; then continue; fi
  git show ":$f" \
    | ALLOWED="$allowed" ALLOW="$allow" FILE="$f" perl -e '
        my %ok = map { ($_ => 1) } split /\n/, $ENV{ALLOWED};
        local $/; my $t = <STDIN>; exit 0 if !defined $t || $t =~ /\0/;   # skip binary files
        my @kinds = (
          ["PAN",                 qr/\b[A-Z]{5}[0-9]{4}[A-Z]\b/],
          ["Aadhaar number",                 qr/\b[2-9][0-9]{3} [0-9]{4} [0-9]{4}\b/],
          ["card number",              qr/\b[0-9]{4}[ -][0-9]{4}[ -][0-9]{4}[ -][0-9]{4}\b/],
          ["long account-like number", qr/(?<![0-9])[0-9]{9,}(?![0-9])/],
          ["phone number",             qr/(?<![0-9])(?:\+91[ -]?|0)?[6-9][0-9]{4}[ -]?[0-9]{5}(?![0-9])/],
          ["personal email",           qr/[A-Za-z0-9._%+-]+\@(?:gmail|googlemail|yahoo|ymail|rediffmail|outlook|hotmail|live|icloud|me|proton|protonmail)\.[A-Za-z]+(?:\.[A-Za-z]+)*/],
        );
        my $bad = 0; my $n = 0;
        for my $line (split /\n/, $t, -1) {
          $n++;
          for my $k (@kinds) {
            my ($kind, $re) = @$k;
            while ($line =~ /($re)/g) {
              next if $ok{$1};
              print "$ENV{FILE}:$n: text shaped like a $kind that is not on $ENV{ALLOW}\n";
              $bad = 1;
            }
          }
        }
        exit $bad;' || fail=1
done < <(files)

if [ "$fail" -ne 0 ]; then
  echo
  echo "Stopped: this looks like personal data. Remove it. If it is a made-up value for a test, add it to $allow."
  exit 1
fi
echo "No personal files or personal numbers found."
