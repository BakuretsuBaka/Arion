#!/usr/bin/env bash
# Releases main as the next version, or carries on where an earlier attempt
# stopped: commit and tag, then the draft, then the build, which publishes it.
# Run by .github/workflows/monthly-release.yml, from the repository's root.
set -euo pipefail

# One release a month, which its commit names.
month=${MONTH:-$(LC_ALL=C date -u +'%B %Y')}
notes_file=.github/next-release.md

# The full notes for version $2 after $1, from the notes on standard input:
# without the headings that have nothing under them.
notes() {
  local written
  written=$(awk '/^## / { heading = $0; next } NF && heading != "" { if (any) print ""; print heading "\n"; heading = "" } NF { any = 1 } NF || any { if (heading == "") print }' | cat -s)
  echo "${written:-Small fixes and improvements.}"
  echo
  echo "[Full changelog](https://github.com/$GITHUB_REPOSITORY/compare/$1...v$2)"
  echo
  echo '**Support Arion**'
  echo
  echo 'I develop Arion in my free time, without ads or subscriptions. If you enjoy using Arion and would like to support its continued development, please consider a small donation via Buy Me a Coffee. You can find the donation button under **Settings → About**.'
  echo
  echo 'Every contribution is greatly appreciated. Thank you for using Arion!'
}

released=$(git log --format=%H --grep="^Release .* for $month\$" -n 1)
if [[ -z "$released" ]]; then
  previous=$(git describe --tags --abbrev=0 --match 'v*')
  if [[ $(git rev-list --count "$previous..HEAD") == 0 ]]; then
    echo "Nothing new since $previous."
    exit 0
  fi
  # What main's own build found broken isn't released.
  read -r status conclusion < <(gh run list --workflow build.yml --branch main --commit "$(git rev-parse HEAD)" --limit 1 \
    --json status,conclusion --jq '.[0] // empty | "\(.status) \(.conclusion)"') || true
  if [[ "${DRY_RUN:-}" != true && -n "${status:-}" ]]; then
    if [[ "$status" != completed ]]; then
      echo "main is still being built; a later run releases it."
      exit 0
    fi
    if [[ "$conclusion" != success ]]; then
      echo "::error::main's last build didn't succeed, so nothing was released."
      exit 1
    fi
  fi
  current=$(sed -n 's/^version: //p' pubspec.yaml)
  IFS=.+ read -r major minor patch build <<< "$current"
  version="$major.$((minor + 1)).0"
  echo "Version $version+$((build + 1)), after $previous"
  if [[ "${DRY_RUN:-}" == true ]]; then
    notes "$previous" "$version" < "$notes_file"
    exit 0
  fi
  sed -i.bak "s/^version: .*/version: $version+$((build + 1))/" pubspec.yaml && rm pubspec.yaml.bak
  # The next version's notes start empty; this one's are in the commit before.
  printf '## New\n\n## Changed\n\n## Fixed\n' > "$notes_file"
  git config user.name 'github-actions[bot]'
  git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
  git commit -qam "Release $version for $month"
  git tag "v$version"
  git push -q --atomic origin HEAD:main "v$version"
  released=$(git rev-parse HEAD)
else
  version=$(git log --format=%s -n 1 "$released" | cut -d' ' -f2)
  previous=$(git describe --tags --abbrev=0 --match 'v*' "$released^")
  echo "Version $version was tagged by an earlier run."
  if [[ "${DRY_RUN:-}" == true ]]; then exit 0; fi
fi
tag="v$version"

if draft=$(gh release view "$tag" --json isDraft --jq .isDraft 2>/dev/null); then
  if [[ "$draft" == false ]]; then
    echo "Already released."
    exit 0
  fi
else
  git show "$released^:$notes_file" | notes "$previous" "$version" > "${RUNNER_TEMP:-/tmp}/notes.md"
  gh release create "$tag" --draft --verify-tag --title "Arion $version" --notes-file "${RUNNER_TEMP:-/tmp}/notes.md"
fi

# A build that is waiting or running publishes it; only a missing or failed one
# is started. A tag pushed from a workflow starts nothing by itself.
runs=$(gh run list --workflow build.yml --branch "$tag" --limit 20 --json status --jq '[.[] | select(.status != "completed")] | length')
if [[ "$runs" != 0 ]]; then
  echo "Its build is under way."
  exit 0
fi
gh workflow run build.yml --ref "$tag"
