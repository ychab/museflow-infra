#!/usr/bin/env bash
# Rewrite the sha256 of the tools of tools.versions to match their version: for the PR of Renovate, which changes the
# version only. Without argument, every tool; otherwise the tools named.
#
# The hash is the one the project publishes (the `checksums` column), and the download must match it. A project that
# publishes none (age, shellcheck): the hash of what was downloaded, the one anyone downloading it again must get.
# A hash moves only with its version (compared to origin/main, or to $BASE_REF): a download that changed under the same version stops the
# script, as it is what the pin is there to catch. Run it on the branch of the PR, then commit tools.versions.
set -euo pipefail

cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

for name in "$@"; do
  grep -qE "^$name " tools.versions || { echo "$name: not in tools.versions" >&2; exit 1; }
done

# The version of each tool on the base of the PR
base_ref=${BASE_REF:-origin/main}
base=$(git show "$base_ref:tools.versions") || { echo "no $base_ref: run git fetch" >&2; exit 1; }

wanted=" $* "
changed=0
while read -r name version url sha _members checksums; do
  [[ $# -eq 0 || $wanted == *" $name "* ]] || continue
  url=${url//\{version\}/$version}

  curl -fsSL --retry 3 -o "$work/download" "$url"
  new=$(sha256sum "$work/download" | cut -d' ' -f1)

  if [[ $checksums != "-" ]]; then
    curl -fsSL --retry 3 -o "$work/checksums" "${checksums//\{version\}/$version}"
    # A line `<hash>  <path>` whose path ends with the file, or a file holding the hash alone
    published=$(awk -v file="${url##*/}" 'NF == 1 { print $1 } $2 ~ ("(^|/)" file "$") { print $1 }' "$work/checksums")
    if [[ $published != "$new" ]]; then
      echo "$name: the download ($new) does not match the checksums of the project (${published:-no line for ${url##*/}})" >&2
      exit 1
    fi
  fi

  if [[ $new == "$sha" ]]; then
    echo "$name $version: unchanged"
  elif [[ $(awk -v n="$name" '$1 == n { print $2 }' <<<"$base") == "$version" ]]; then
    echo "$name $version: the download changed under the same version ($sha -> $new): not rewritten" >&2
    exit 1
  else
    # Only the hash of this tool's line: the layout of the file stays
    sed -i -E "s/^($name +[^ ]+ +[^ ]+ +)[0-9a-f]{64}/\1$new/" tools.versions
    echo "$name $version: $sha -> $new"
    changed=1
  fi
done < <(grep -vE '^\s*(#|$)' tools.versions)

[[ $changed -eq 0 ]] || echo "tools.versions changed: commit it."
