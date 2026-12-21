#!/usr/bin/env bash
# Downloads the web app from a GitHub release into ./dist, which Caddy serves
# at /app/. Run on the server after upgrading; no restart needed.
#
#   ./fetch-web.sh            # latest release
#   ./fetch-web.sh v0.4.0     # a specific one
set -euo pipefail
cd "$(dirname "$0")"
repo=alfinjiji/homeops
tag=${1:-}
if [[ -z $tag ]]; then
  # Read the whole reply first: piping into grep -m1 closes the pipe early,
  # which makes curl fail.
  latest=$(curl -fsSL "https://api.github.com/repos/$repo/releases/latest")
  tag=$(grep -m1 '"tag_name"' <<<"$latest" | cut -d'"' -f4)
fi
[[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "unexpected tag: $tag" >&2; exit 1; }
file="homeops_${tag#v}_web.tar.gz"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
base="https://github.com/$repo/releases/download/$tag"
curl -fsSL -o "$tmp/$file" "$base/$file"
curl -fsSL -o "$tmp/sha256sums.txt" "$base/sha256sums.txt"
(cd "$tmp" && grep " $file\$" sha256sums.txt | sha256sum -c -)
mkdir "$tmp/dist"
tar -xzf "$tmp/$file" -C "$tmp/dist"
# Swap the folder contents in place: Caddy has ./dist's parent mounted.
rm -rf dist.old
[[ -d dist ]] && mv dist dist.old
mv "$tmp/dist" dist
chmod -R a+rX dist
rm -rf dist.old
echo "Web app $tag is in $(pwd)/dist — open https://<server>/app/"
