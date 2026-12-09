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

if [ "$mode" = "--staged" ]; then
  files() { git diff --cached --name-only --diff-filter=ACMR; }
else
  files() { git ls-files; }
fi

# 1. Files that .gitignore keeps out, or whose kind is a personal paper, a data
#    export or a key, outside the made-up test fixtures.
ignored="$(files | git check-ignore --no-index --stdin || true)"
if [ -n "$ignored" ]; then
  echo "Files that .gitignore keeps out are in git:"; echo "$ignored"; fail=1
fi
kinds='\.(pdf|xlsx|xls|csv|html?|jpe?g|png|heic|tiff?|eml|msg|mbox|zip|sqlite|db|dump|dmg|p12|key|pem|cer|mobileprovision|keychain(-db)?)$|(^|/)\.env(\.|$)|^finance_docs/'
bad_files="$(files | grep -iE "$kinds" | grep -vE '^Tests/[^/]+/Fixtures/' || true)"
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
  if [ "$mode" = "--staged" ]; then git show ":$f"; else cat -- "$f"; fi \
    | ALLOW="$allow" FILE="$f" perl -e '
        open(my $a, "<", $ENV{ALLOW}) or die "no $ENV{ALLOW}\n";
        my %ok = map { chomp; ($_ => 1) } <$a>;
        local $/; my $t = <STDIN>; exit 0 if !defined $t || $t =~ /\0/;   # skip binary files
        my @kinds = (
          ["PAN",                 qr/\b[A-Z]{5}[0-9]{4}[A-Z]\b/],
          ["Aadhaar number",                 qr/\b[2-9][0-9]{3} [0-9]{4} [0-9]{4}\b/],
          ["card number",              qr/\b[0-9]{4}[ -][0-9]{4}[ -][0-9]{4}[ -][0-9]{4}\b/],
          ["long account-like number", qr/\b[0-9]{9,18}\b/],
          ["phone number",             qr/\+91[ -]?[0-9]{5}[ -]?[0-9]{5}/],
          ["personal email",           qr/[A-Za-z0-9._%+-]+\@(?:gmail|googlemail|yahoo|ymail|rediffmail|outlook|hotmail|live|icloud|me|proton|protonmail)\.[A-Za-z.]+/],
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
