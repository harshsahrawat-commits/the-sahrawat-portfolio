#!/usr/bin/env bash
# Tests for scripts/check-outside-pull-request.sh, run in GitHub's
# "Outside pull requests leave Mac and rules files alone" job. Each case makes a
# throwaway repository, adds one made-up change on a side branch, and checks the
# script's answer. The side branch is never checked out by the script.
set -uo pipefail
top="$(git rev-parse --show-toplevel)"
script="$top/scripts/check-outside-pull-request.sh"
failures=0
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

try() { # try <stop|pass> <name> <path to add on the side branch>
  local want="$1" name="$2" path="$3"
  rm -rf "$work/r"; mkdir -p "$work/r/Sources"
  ( cd "$work/r" && git init -q -b main && git config user.email t@example.com && git config user.name t \
      && echo 'let a = 1' > Sources/Main.swift && git add -A && git commit -qm base \
      && git checkout -qb fork && mkdir -p "$(dirname "$path")" && echo 'changed' > "$path" \
      && git add -f "$path" && git commit -qm change && git checkout -q main )
  ( cd "$work/r" && bash "$script" main fork ) > "$work/out" 2>&1; local rc=$?
  local branch; branch="$(cd "$work/r" && git rev-parse --abbrev-ref HEAD)"
  if [ "$branch" != main ]; then echo "FAILED: $name: the script moved the checkout"; failures=$((failures+1)); return; fi
  if [ "$want" = stop ] && [ $rc -ne 1 ]; then echo "FAILED: $name was let through"; failures=$((failures+1)); return; fi
  if [ "$want" = pass ] && [ $rc -ne 0 ]; then echo "FAILED: $name was stopped:"; sed 's/^/    /' "$work/out"; failures=$((failures+1)); return; fi
  echo "ok: $name"
}

try stop "Claude's settings (hooks)" ".claude/settings.json"
try stop "the Supermemory plugin's settings" ".claude/.supermemory-claude/config.json"
try stop "Claude's settings spelled in capitals (the Mac ignores case)" ".Claude/settings.json"
try stop "a git hook" ".githooks/post-checkout"
try stop "a GitHub workflow" ".github/workflows/checks.yml"
try stop "a script" "scripts/build-app.sh"
try stop "Swift's package file (plugins run while building)" "Package.swift"
try stop "CLAUDE.md" "CLAUDE.md"
try stop "a shared rules copy" "docs/code-review.md"
try stop "the security note (its list tells a reviewer what to let pass)" "docs/SECURITY.md"
try stop ".gitignore" ".gitignore"
try stop "a CLAUDE.md in a lower folder" "Sources/TSPCore/CLAUDE.md"
try stop "a CLAUDE.local.md in a lower folder" "Tests/CLAUDE.local.md"
try stop "a CLAUDE.local.md at the top" "CLAUDE.local.md"
try stop "a .claude folder in a lower folder (skills)" "Sources/.claude/skills/review/SKILL.md"
try stop "a .claude folder in a lower folder (agents)" "Tests/.claude/agents/helper.md"
try stop "a project MCP server list" ".mcp.json"
try stop "a .claude file whose name git quotes" '.claude/skills/a"b/SKILL.md'
try stop "a .claude file whose name holds a tab" "$(printf '.claude/a\tb.json')"
try stop "Swift's resolved package list" "Package.resolved"
try stop "Swift's package folder" ".swiftpm/configuration/plugins.json"
try stop "a package file for one Swift version" "Package@swift-6.0.swift"
try stop ".gitattributes" ".gitattributes"
try stop ".gitmodules" ".gitmodules"
try stop "the other shared rules copy" "docs/working-rules.md"
try pass "app code" "Sources/TSPCore/Feature.swift"
try pass "a test" "Tests/TSPCoreTests/FeatureTests.swift"
try pass "another document" "docs/notes.md"

# Links: a folder name pointing elsewhere, and any link at all.
try_link() { # try_link <name> <link path> <target>
  local name="$1" path="$2" target="$3"
  rm -rf "$work/r"; mkdir -p "$work/r/Sources"
  ( cd "$work/r" && git init -q -b main && git config user.email t@example.com && git config user.name t \
      && echo 'let a = 1' > Sources/Main.swift && git add -A && git commit -qm base \
      && git checkout -qb fork && mkdir -p "$(dirname "$path")" && ln -s "$target" "$path" \
      && git add "$path" && git commit -qm link && git checkout -q main )
  ( cd "$work/r" && bash "$script" main fork ) > "$work/out" 2>&1
  if [ $? -ne 1 ]; then echo "FAILED: $name was let through"; failures=$((failures+1)); else echo "ok: $name"; fi
}
try_link "a link named .claude in a lower folder" "Sources/.claude" "evil"
try_link "a link named .githooks" ".githooks" "evil"
try_link "a link named scripts" "scripts" "evil"
try_link "a link named .github" ".github" "evil"
try_link "a link named .swiftpm" ".swiftpm" "evil"
try_link "a link anywhere, pointing out of the checkout" "Sources/notes" "../../.ssh"

# A commit it cannot read is never "fine".
( cd "$work/r" && bash "$script" main "$(printf '%040d' 1)" ) > "$work/out" 2>&1
if [ $? -eq 0 ]; then echo "FAILED: a commit that does not exist was let through"; failures=$((failures+1)); else echo "ok: a commit that does not exist is not let through"; fi

echo
if [ "$failures" -ne 0 ]; then echo "$failures outside-pull-request test(s) failed."; exit 1; fi
echo "All outside-pull-request tests passed."
