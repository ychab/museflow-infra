#!/usr/bin/env bash
# Write in apps/local/helmrelease.yaml the newest build of `main` of MuseFlow published on ghcr.io. It commits nothing.
set -euo pipefail

cd "$(dirname "$0")/.."
release=apps/local/helmrelease.yaml
image=ychab/museflow
registry=https://ghcr.io
line='^( +tag: )([^ ]+)$'

old=$(sed -nE "s/$line/\2/p" "$release")
[[ -n $old && $old != *$'\n'* ]] || { echo "$release: expected one 'tag:' line" >&2; exit 1; }

# A public image: the registry still wants a token, given to anyone
token=$(curl -fsS --retry 3 "$registry/token?service=ghcr.io&scope=repository:$image:pull" | jq -er .token)

headers=$(mktemp)
trap 'rm -f "$headers"' EXIT

# The tags come in pages, in no order that helps: read them all, the next one named by the `Link` header
tags=
page="/v2/$image/tags/list?n=1000"
while [[ -n $page ]]; do
  body=$(curl -fsS --retry 3 -D "$headers" -H "Authorization: Bearer $token" "$registry$page")
  tags+=$(jq -r '.tags[]?' <<<"$body")$'\n'
  page=$(sed -nE 's/^[Ll]ink: *<([^>]+)>; *rel="next".*/\1/p' "$headers")
done

# The run number sorts as a number: as text, main-999 would come after main-1000
new=$(grep -E '^main-[0-9]+-[0-9a-f]+$' <<<"$tags" | sort -t- -k2,2n | tail -n 1) ||
  { echo "no main-<run>-<sha> tag on $registry/$image: $release is left as it is" >&2; exit 1; }

sed -i -E "s/$line/\1$new/" "$release"
echo "old: $old"
echo "new: $new"
