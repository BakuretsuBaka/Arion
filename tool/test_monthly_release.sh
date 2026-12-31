#!/usr/bin/env bash
# Checks tool/monthly_release.sh against a throwaway repository and a stand-in
# for gh: nothing leaves this computer.
set -euo pipefail
script="$(cd "$(dirname "$0")" && pwd)/monthly_release.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export MONTH='February 2027' STATE="$work/state" RUNNER_TEMP="$work" GITHUB_REPOSITORY=example/repo PATH="$work/bin:$PATH"
mkdir -p "$STATE" "$work/bin"
cat > "$work/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
  'release view') [[ -f "$STATE/draft" ]] && cat "$STATE/draft" ;;
  'release create') [[ -f "$STATE/fail_create" ]] && exit 1; echo true > "$STATE/draft"; echo create >> "$STATE/log" ;;
  'run list') [[ "$*" == *--commit* ]] && { cat "$STATE/main" 2>/dev/null; exit 0; }; cat "$STATE/running" 2>/dev/null || echo 0 ;;
  'workflow run') [[ -f "$STATE/fail_dispatch" ]] && exit 1; echo dispatch >> "$STATE/log" ;;
esac
GH
chmod +x "$work/bin/gh"
git init -q --bare "$work/remote.git"
git clone -q "$work/remote.git" "$work/repo" 2>/dev/null
cd "$work/repo"
git checkout -q -b main
mkdir .github
echo 'version: 1.22.0+104' > pubspec.yaml
printf '## New\n\n## Changed\n- A changed thing\n\n## Fixed\n' > .github/next-release.md
git add -A && git -c user.name=t -c user.email=t@t commit -qm start && git tag v1.22.0
echo x > change && git add -A && git -c user.name=t -c user.email=t@t commit -qm change && git push -q origin main v1.22.0

count() { git rev-list --count HEAD; }
expect() { [[ "$1" == "$2" ]] || { echo "FAIL $3: got '$1', expected '$2'"; exit 1; }; }

DRY_RUN=true "$script" >/dev/null
expect "$(count)" 2 'a dry run commits nothing'
echo 'in_progress ' > "$STATE/main"; "$script" >/dev/null
expect "$(count)" 2 'waits while main is being built'
echo 'completed failure' > "$STATE/main"; "$script" >/dev/null && { echo 'FAIL: a broken main should fail the run'; exit 1; }
expect "$(count)" 2 'a broken main is not released'
echo 'completed success' > "$STATE/main"
touch "$STATE/fail_create"
"$script" >/dev/null && { echo 'FAIL: a failed draft should fail the run'; exit 1; }
expect "$(count)" 3 'tagged'
rm "$STATE/fail_create"; touch "$STATE/fail_dispatch"
"$script" >/dev/null && { echo 'FAIL: a failed dispatch should fail the run'; exit 1; }
rm "$STATE/fail_dispatch"
"$script" >/dev/null
expect "$(count)" 3 'one release commit however often it runs'
expect "$(tr '\n' ' ' < "$STATE/log")" 'create dispatch ' 'one draft, one build'
echo 1 > "$STATE/running"; "$script" >/dev/null
expect "$(grep -c dispatch "$STATE/log")" 1 'no second build while one runs'
echo 0 > "$STATE/running"; "$script" >/dev/null
expect "$(grep -c dispatch "$STATE/log")" 2 'a failed build is started again'
echo false > "$STATE/draft"; "$script" >/dev/null
expect "$(grep -c dispatch "$STATE/log")" 2 'a published release is left alone'
expect "$(git ls-remote --tags origin | grep -c v1.23.0)" 1 'the tag is on the remote'
grep -q 'A changed thing' "$RUNNER_TEMP/notes.md"
expect "$(grep '^## ' "$RUNNER_TEMP/notes.md")" '## Changed' 'no empty headings'
expect "$(grep -c thing .github/next-release.md || true)" 0 'the next notes start empty'
grep -q 'compare/v1.22.0...v1.23.0' "$RUNNER_TEMP/notes.md"

rm "$STATE/draft"; export MONTH='March 2027'
"$script" >/dev/null
expect "$(count)" 3 'nothing new, no release'
echo y > change && git -c user.name=t -c user.email=t@t commit -qam change
"$script" >/dev/null
expect "$(count)" 5 'released again the month after'
expect "$(git log --format=%s -n 1)" 'Release 1.24.0 for March 2027' 'the next version'
expect "$(head -1 "$RUNNER_TEMP/notes.md")" 'Small fixes and improvements.' 'notes without a line'
echo OK
