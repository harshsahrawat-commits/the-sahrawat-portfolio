#!/usr/bin/env bash
# Guard for a public repository. It fails when git holds:
#   - a file .gitignore keeps out, or a file whose kind is a paper, a spreadsheet,
#     a photo, a saved email, an archive, a database or a key;
#   - a file it cannot read as text (binary or UTF-16), except the app's font;
#   - text, or a file name, shaped like a PAN, Aadhaar, card, account or phone
#     number or a personal webmail address that is not on the made-up list
#     scripts/made-up-values.txt (written with spaces, hyphens or another case too).
#
#   scripts/check-no-personal-data.sh                  every file in git's index
#   scripts/check-no-personal-data.sh --staged         what is about to be committed (the pre-commit hook)
#   scripts/check-no-personal-data.sh --commits A..B   every file each commit in the range adds or changes
#                                                      (GitHub's check: a value added and removed later still fails)
#
# It reads what git holds, never the working folder, and it never prints a
# value it finds, not even part of one: only the place and the kind, so a real
# number caught here never reaches a public log.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

mode="${1:-all}"
range="${2:-}"
allow="scripts/made-up-values.txt"

# Pairs of "<where to read from><TAB><path>", one per line; where is ":" for
# git's index or a commit id.
case "$mode" in
  all)
    tip=":"
    pairs="$(git -c core.quotePath=false ls-files | sed 's/^/:\t/')" ;;
  --staged)
    tip=":"
    pairs="$(git -c core.quotePath=false diff --cached --name-only --diff-filter=ACMRT | sed 's/^/:\t/')" ;;
  --commits)
    [ -n "$range" ] || { echo "usage: $0 --commits A..B"; exit 2; }
    tip="${range##*..}"
    pairs=""
    for c in $(git rev-list "$range"); do
      parent="$(git rev-parse -q --verify "$c^1" || true)"
      if [ -n "$parent" ]; then
        changed="$(git -c core.quotePath=false diff --name-only --diff-filter=ACMRT "$parent" "$c")"
      else
        changed="$(git -c core.quotePath=false ls-tree -r --name-only "$c")"
      fi
      if [ -n "$changed" ]; then pairs="$pairs$(printf '%s\n' "$changed" | sed "s/^/$c\t/")"$'\n'; fi
    done ;;
  *) echo "usage: $0 [--staged | --commits A..B]"; exit 2 ;;
esac

if [ "$tip" = ":" ]; then allowed="$(git show ":$allow" 2>/dev/null || cat "$allow")"
else allowed="$(git show "$tip:$allow" 2>/dev/null || cat "$allow")"; fi

ignored="$(printf '%s\n' "$pairs" | cut -f2- | sed '/^$/d' | sort -u | git check-ignore --no-index --stdin || true)"

PERL=$(cat <<'PERL'
use strict; use warnings;
my %ok;
for my $v (split /\n/, $ENV{ALLOWED}) {
  next if $v =~ /^#/ || $v eq '';
  $ok{$v} = 1; $ok{uc $v} = 1; $ok{lc $v} = 1;
  (my $d = $v) =~ s/[^0-9]//g; $ok{"#$d"} = 1 if $v =~ /^[0-9+ -]+$/;
}
my %ignored = map { ($_ => 1) } grep { length } split /\n/, $ENV{IGNORED};
my $font = qr{^Sources/TSPApp/Resources/Fonts/BricolageGrotesque\.ttf$};
my $kinds = qr{\.(pdf|doc|docx|odt|rtf|pages|numbers|key|ppt|pptx|odp|ods|xlsx|xls|csv|html?|mht|mhtml|jpe?g|png|gif|webp|bmp|heic|heif|tiff?|svg|eml|msg|mbox|zip|7z|rar|tar|gz|tgz|bz2|xz|sqlite|db|dump|dmg|p12|pem|cer|mobileprovision|keychain|keychain-db)$|(^|/)\.env(\.|$)|^finance_docs/}i;
my $csv_fixture = qr{^Tests/.*/Fixtures/.*\.csv$}i;
my @shapes = (
  ["PAN",                            qr/(?<![A-Za-z0-9])([A-Za-z]{5}[0-9]{4}[A-Za-z])(?![A-Za-z])/],
  ["Aadhaar number",                 qr/(?<![0-9])([2-9][0-9]{3}[ -][0-9]{4}[ -][0-9]{4})(?![0-9])/],
  ["card number",                    qr/(?<![0-9])([0-9]{4}[ -][0-9]{4}[ -][0-9]{4}[ -][0-9]{4})(?![0-9])/],
  ["long account-like number",       qr/(?<![0-9])([0-9]{9,})(?![0-9])/],
  ["account or phone number written in groups", qr/(?<![0-9])((?:[0-9]{3,}[ -]){1,5}[0-9]{2,})(?![0-9])/],
  ["phone number",                   qr/(?<![0-9])((?:\+91[ -]?|0)?[6-9][0-9]{4}[ -]?[0-9]{5})(?![0-9])/],
  ["personal email",                 qr/([A-Za-z0-9._%+-]+@(?:gmail|googlemail|yahoo|ymail|rediffmail|outlook|hotmail|live|icloud|me|proton|protonmail)\.[A-Za-z]+(?:\.[A-Za-z]+)*)/i],
);
sub listed { my ($v) = @_;
  return 1 if $ok{$v} || $ok{uc $v} || $ok{lc $v};
  if ($v =~ /^[0-9+ -]+$/) { (my $d = $v) =~ s/[^0-9]//g; return 1 if $ok{"#$d"} }
  return 0 }
sub shapes_in { my ($text) = @_; my @found;
  for my $s (@shapes) { my ($kind, $re) = @$s;
    while ($text =~ /$re/g) { my $v = $1;
      if ($kind =~ /groups/) { (my $d = $v) =~ s/[^0-9]//g; next if length($d) < 9 }
      push @found, $kind unless listed($v) } }
  return @found }
sub a { $_[0] =~ /^[AEIOU]/i ? "an $_[0]" : "a $_[0]" }
sub hide { my ($text) = @_;
  for my $s (@shapes) { my $re = $s->[1]; $text =~ s/$re/listed($1) ? $1 : "[hidden]"/ge }
  return $text }
my $bad = 0; my %seen;
for my $pair (split /\n/, $ENV{PAIRS}) {
  next unless length $pair;
  my ($ref, $path) = split /\t/, $pair, 2;
  next if $seen{"$ref\t$path"}++;
  my $shown = hide($path);   # a number in a file name is never printed either
  my $where = $ref eq ':' ? $shown : substr($ref, 0, 7) . " $shown";
  if ($ignored{$path}) { print "$where: a file .gitignore keeps out\n"; $bad = 1 }
  if ($path =~ $kinds && $path !~ $csv_fixture) { print "$where: a kind of file that holds papers, data or keys\n"; $bad = 1 }
  for my $k (shapes_in($path)) { print "$where: the file name holds what looks like ", a($k), ", not on the made-up list\n"; $bad = 1 }
  next if $path =~ m{^(docs/working-rules\.md|docs/code-review\.md|scripts/made-up-values\.txt|Package\.resolved)$};
  my $spec = ($ref eq ':' ? ':' : "$ref:") . $path;
  open(my $fh, '-|', 'git', 'show', $spec) or die "git show $spec: $!\n";
  binmode $fh; my $t = do { local $/; <$fh> }; close $fh;
  $t = '' unless defined $t;
  if ($t =~ /\0/) {
    next if $path =~ $font;
    print "$where: a file the guard cannot read as text (binary or UTF-16)\n"; $bad = 1; next;
  }
  my $n = 0;
  for my $line (split /\n/, $t, -1) { $n++;
    for my $k (shapes_in($line)) { print "$where:$n: what looks like ", a($k), ", not on the made-up list\n"; $bad = 1 } }
}
exit $bad;
PERL
)

fail=0
PAIRS="$pairs" ALLOWED="$allowed" IGNORED="$ignored" perl -e "$PERL" || fail=1

if [ "$fail" -ne 0 ]; then
  cat <<EOF

Stopped: this looks like personal data. If it is a made-up value for a test, add it to $allow.
Deleting it in a new commit is not enough: git keeps every commit, and a pushed one stays public.
If it was never pushed, take it out of the commit itself (amend the commit, or rebuild the branch without it).
If it was pushed, stop and tell Harsh at once.
EOF
  exit 1
fi
echo "No personal files or personal numbers found."
