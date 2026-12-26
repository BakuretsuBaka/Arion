#!/usr/bin/env bash
# Copies a published GitHub release, its notes and its installers, to GitLab.
# Run by .github/workflows/build.yml with GITLAB_TOKEN, or by hand with a
# signed-in glab. Running it again fills in what is missing.
#   tool/gitlab_release.sh v1.2.3 folder-with-the-installers
set -euo pipefail

tag=$1
dir=$2
project=bakuretsubaka/Arion
path=projects/bakuretsubaka%2FArion

# api METHOD PATH [curl-style body file] [content type]
api() {
  local method=$1 target=$2 body=${3:-} type=${4:-application/json}
  if [[ -n "${GITLAB_TOKEN:-}" ]]; then
    local args=(--fail-with-body -sS -X "$method" -H "PRIVATE-TOKEN: $GITLAB_TOKEN")
    if [[ -n "$body" ]]; then args+=(-H "Content-Type: $type" --upload-file "$body"); fi
    curl "${args[@]}" "https://gitlab.com/api/v4/$target"
  else
    local args=(-X "$method")
    if [[ -n "$body" ]]; then args+=(-H "Content-Type: $type" --input "$body"); fi
    glab api "${args[@]}" "$target"
  fi
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The tag first: a release there needs it.
if [[ -n "${GITLAB_TOKEN:-}" ]]; then
  git push -q "https://oauth2:$GITLAB_TOKEN@gitlab.com/$project.git" "refs/tags/$tag"
else
  git -c credential.helper= -c credential.helper='!glab auth git-credential' \
    push -q "https://gitlab.com/$project.git" "refs/tags/$tag"
fi

names=()
for file in "$dir"/Arion-*; do names+=("${file##*/}"); done
(cd "$dir" && { sha256sum "${names[@]}" 2>/dev/null || shasum -a 256 "${names[@]}"; }) > "$work/SHA256SUMS"

links='[]'
for name in "${names[@]}" SHA256SUMS; do
  file="$dir/$name"
  if [[ "$name" == SHA256SUMS ]]; then file="$work/$name"; fi
  echo "Uploading $name"
  api PUT "$path/packages/generic/release-assets/$tag/$name" "$file" application/octet-stream >/dev/null
  links=$(jq --arg name "$name" --arg url "https://gitlab.com/api/v4/$path/packages/generic/release-assets/$tag/$name" \
    '. + [{name: $name, url: $url, link_type: "package"}]' <<< "$links")
done

gh release view "$tag" --json body --jq .body > "$work/notes.md"
if api GET "$path/releases/$tag" >/dev/null 2>&1; then
  # Each link on its own: one that is there already is refused.
  for i in $(seq 0 $(($(jq length <<< "$links") - 1))); do
    jq ".[$i]" <<< "$links" > "$work/link.json"
    api POST "$path/releases/$tag/assets/links" "$work/link.json" >/dev/null 2>&1 || true
  done
else
  jq -n --arg tag "$tag" --arg name "Arion ${tag#v}" --rawfile description "$work/notes.md" --argjson links "$links" \
    '{tag_name: $tag, name: $name, description: $description, assets: {links: $links}}' > "$work/release.json"
  api POST "$path/releases" "$work/release.json" >/dev/null
fi

# Say so if anything is missing.
api GET "$path/releases/$tag" > "$work/there.json"
for name in "${names[@]}" SHA256SUMS; do
  jq -e --arg name "$name" 'any(.assets.links[]; .name == $name)' "$work/there.json" >/dev/null ||
    { echo "Missing on GitLab: $name" >&2; exit 1; }
done
echo "$tag is on GitLab."
