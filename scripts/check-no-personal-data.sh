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
cd "$(git rev-parse --show-toplevel)"

case "${1:-}" in
  ""|--staged) ;;
  --commits|--message) [ -n "${2:-}" ] || { echo "usage: $0 $1 <${1#--}>"; exit 2; } ;;
  *) echo "usage: $0 [--staged | --message FILE | --commits A..B]"; exit 2 ;;
esac

PERL=$(cat <<'PERL'
use strict; use warnings;
use File::Temp qw(tempfile);
my ($mode, $arg) = @ARGV;
$mode = 'all' unless defined $mode && length $mode;
my $allow = 'scripts/made-up-values.txt';
my $bad = 0;
sub stop { print "$_[0]\n"; $bad = 1 }

# git's own messages can echo a file name, so they never reach the log.
open(STDERR, '>', '/dev/null');

# Runs git and returns its output, or undef when git fails (any exit but those allowed).
sub git { my ($ok_codes, @cmd) = @_;
  open(my $fh, '-|', 'git', @cmd) or return undef;
  binmode $fh; my $out = do { local $/; <$fh> }; close $fh;
  my $code = $? >> 8; return undef if $? & 127;
  return (grep { $_ == $code } @$ok_codes) ? ($out // '') : undef }
sub names { my ($out) = @_; return grep { length } split /\0/, $out }

# What to check: [ref, path] pairs, where ref is ":0" for git's index or a commit id.
my (@pairs, @messages, $tip);
if ($mode eq 'all') {
  $tip = ':0';
  my $o = git([0], 'ls-files', '-z') // do { stop("could not list git's files"); '' };
  push @pairs, map { [':0', $_] } names($o);
} elsif ($mode eq '--staged') {
  $tip = ':0';
  my $o = git([0], 'diff', '--cached', '--name-only', '-z', '--no-renames', '--diff-filter=ACMRT') // do { stop("could not list the staged files"); '' };
  push @pairs, map { [':0', $_] } names($o);
} elsif ($mode eq '--message') {
  $tip = ':0';
  open(my $fh, '<:raw', $arg) or do { stop("could not read the commit message"); exit 1 };
  my $text = do { local $/; <$fh> }; close $fh;
  $text =~ s/^# -+ >8 -+\n.*//ms;          # git's "everything below is ignored" line
  $text = join "\n", grep { !/^#/ } split /\n/, $text;
  push @messages, ['the commit message', $text];
} elsif ($mode eq '--commits') {
  ($tip = $arg) =~ s/^.*\.\.\.?//;
  my $o = git([0], 'rev-list', '--parents', $arg);
  if (!defined $o) { stop("could not read the commits in $arg"); $o = '' }
  for my $line (split /\n/, $o) {
    my ($c, $parent) = split / /, $line;
    my $short = substr($c, 0, 7);
    my $files = defined $parent
      ? git([0], 'diff', '--name-only', '-z', '--no-renames', '--diff-filter=ACMRT', $parent, $c)
      : git([0], 'ls-tree', '-r', '-z', '--name-only', $c);
    if (!defined $files) { stop("$short: could not list this commit's files"); next }
    push @pairs, map { [$c, $_] } names($files);
    my $msg = git([0], 'log', '-1', '--format=%B', $c);
    if (!defined $msg) { stop("$short: could not read this commit's message"); next }
    push @messages, ["$short message", $msg];
  }
}

# The made-up list, as git holds it at the tip being checked.
my $listed_text = git([0], 'cat-file', 'blob', ($tip eq ':0' ? ":0:$allow" : "$tip:$allow"));
if (!defined $listed_text) {
  if (open(my $fh, '<', $allow)) { local $/; $listed_text = <$fh>; close $fh } else { $listed_text = '' }
}
my %ok;
for my $v (split /\n/, $listed_text) {
  next if $v =~ /^#/ || $v eq '';
  $ok{$v} = 1; $ok{uc $v} = 1; $ok{lc $v} = 1;
  (my $d = $v) =~ s/[^0-9]//g; $ok{"#$d"} = 1 if $v =~ /^[0-9+ -]+$/;
}

# Which paths .gitignore keeps out.
my %ignored;
my %paths = map { ($_->[1] => 1) } @pairs;
if (%paths) {
  my ($tfh, $tname) = tempfile(UNLINK => 1); binmode $tfh;
  print $tfh join("\0", sort keys %paths), "\0"; close $tfh;
  my $o;
  if (open(my $fh, '-|', 'sh', '-c', 'exec git check-ignore --no-index -z --stdin < "$1"', 'sh', $tname)) {
    binmode $fh; $o = do { local $/; <$fh> }; close $fh;
    $o = undef unless ($? >> 8) == 0 || ($? >> 8) == 1;
  }
  if (defined $o) { %ignored = map { ($_ => 1) } names($o) } else { stop("could not ask .gitignore which files it keeps out") }
}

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
sub hide { my ($text) = @_;   # a number in a file name is never printed either
  for my $s (@shapes) { my $re = $s->[1]; $text =~ s/$re/listed($1) ? $1 : "[hidden]"/ge }
  $text =~ s/[\x00-\x1f\x7f]/?/g;
  return $text }
sub scan { my ($where, $text) = @_; my $n = 0;
  for my $line (split /\n/, $text, -1) { $n++;
    for my $k (shapes_in($line)) { stop("$where:$n: what looks like " . a($k) . ", not on the made-up list") } } }

my %seen;
for my $p (@pairs) {
  my ($ref, $path) = @$p;
  next if $seen{"$ref\0$path"}++;
  my $shown = hide($path);
  my $where = $ref eq ':0' ? $shown : substr($ref, 0, 7) . " $shown";
  stop("$where: a file .gitignore keeps out") if $ignored{$path};
  stop("$where: a kind of file that holds papers, data or keys") if $path =~ $kinds && $path !~ $csv_fixture;
  stop("$where: the file name holds what looks like " . a($_) . ", not on the made-up list") for shapes_in($path);
  next if $path =~ m{^(docs/working-rules\.md|docs/code-review\.md|scripts/made-up-values\.txt|Package\.resolved)$};
  my $t = git([0], 'cat-file', 'blob', "$ref:$path");
  if (!defined $t) { stop("$where: a file the guard could not read"); next }
  if ($t =~ /\0/) {
    next if $path =~ $font;
    stop("$where: a file the guard cannot read as text (binary or UTF-16)"); next;
  }
  scan($where, $t);
}
scan($_->[0], $_->[1]) for @messages;
exit $bad;
PERL
)

if ! perl -e "$PERL" -- "${1:-}" "${2:-}"; then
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
