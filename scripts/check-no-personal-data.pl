#!/usr/bin/perl
# The guard itself; scripts/check-no-personal-data.sh runs it (see there for what it
# checks and how to run it). It lives in its own file so that no shell has to read it:
# macOS's own bash 3.2 misreads a long quoted script inside $(...).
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
  # Every line is checked, "#" lines included: git keeps them when the message comes
  # from -m or -F, and a line git drops costs nothing to check.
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
# Not personal numbers: a full 40-character commit id (as in "This reverts commit ...")
# and GitHub's private-email address for an account (digits+name@users.noreply.github.com,
# as in a Co-authored-by line). Each is blanked before the shapes are looked for.
sub not_personal { my ($line) = @_;
  $line =~ s/(?<![0-9A-Za-z])[0-9a-f]{40}(?![0-9A-Za-z])/ /g;
  $line =~ s/(?<![0-9A-Za-z])[0-9]+\+[A-Za-z0-9-]+(?:\[bot\])?\@users\.noreply\.github\.com/ /gi;
  return $line }
sub scan { my ($where, $text) = @_; my $n = 0;
  for my $line (map { not_personal($_) } split /\n/, $text, -1) { $n++;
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
