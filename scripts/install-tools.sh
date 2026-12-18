#!/usr/bin/env bash
# Install the CLI tools listed in tools.versions: download, verify the sha256, then install.
# A hash mismatch stops everything before anything is installed.
set -euo pipefail

cd "$(dirname "$0")/.."
dest="${BIN_DIR:-$HOME/.local/bin}"
mkdir -p "$dest"

# `checksums` is read by scripts/bump-tool.sh only
grep -vE '^\s*(#|$)' tools.versions | while read -r name version url sha members _checksums; do
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  echo "==> $name $version"
  curl -fsSL --retry 3 -o "$work/download" "${url//\{version\}/$version}"
  echo "$sha  $work/download" | sha256sum -c --quiet -
  members=${members//\{version\}/$version}
  if [ "$members" = "-" ]; then
    install -m 0755 "$work/download" "$dest/$name"
  else
    mkdir "$work/extract"
    tar -xzf "$work/download" -C "$work/extract"
    for member in ${members//,/ }; do
      install -m 0755 "$work/extract/$member" "$dest/$(basename "$member")"
    done
  fi
  rm -rf "$work"
done
echo "Installed in $dest"
