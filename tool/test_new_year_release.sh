#!/usr/bin/env bash
# Checks tool/new_year_release.sh against a throwaway repository and a stand-in
# for gh: nothing leaves this computer.
set -euo pipefail
script="$(cd "$(dirname "$0")" && pwd)/new_year_release.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export STATE="$work/state" RUNNER_TEMP="$work" GITHUB_REPOSITORY=example/repo PATH="$work/bin:$PATH"
mkdir -p "$STATE" "$work/bin"
cat > "$work/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
  'release view') [[ -f "$STATE/draft" ]] && cat "$STATE/draft" ;;
  'release create') [[ -f "$STATE/fail_create" ]] && exit 1; echo true > "$STATE/draft"; echo create >> "$STATE/log" ;;
  'run list') cat "$STATE/running" 2>/dev/null || echo 0 ;;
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
echo 'Happy New Year!' > .github/next-release.md
git add -A && git -c user.name=t -c user.email=t@t commit -qm start && git tag v1.22.0
echo x > change && git add -A && git -c user.name=t -c user.email=t@t commit -qm change && git push -q origin main v1.22.0

count() { git rev-list --count HEAD; }
expect() { [[ "$1" == "$2" ]] || { echo "FAIL $3: got '$1', expected '$2'"; exit 1; }; }

DRY_RUN=true "$script" >/dev/null
expect "$(count)" 2 'a dry run commits nothing'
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
grep -q 'Happy New Year!' "$RUNNER_TEMP/notes.md" && grep -q 'compare/v1.22.0...v1.23.0' "$RUNNER_TEMP/notes.md"
echo OK
