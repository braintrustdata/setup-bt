#!/usr/bin/env bash
# update-checksums.sh <version>
# Adds a bt release to checksums.json and makes it the default if it is the newest. Every archive is
# downloaded and hashed; the hash must also match the release's per-archive .sha256
# file and GitHub's asset digest. (The release's aggregate sha256.sum is not used:
# for v0.36.0 its Windows entries do not match the published archives.)
# Requires curl, jq and gh (authenticated, for the asset digests).
set -euo pipefail

version="${1#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "usage: $0 <version>" >&2; exit 2; }
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
file="$repo/checksums.json"
targets=(
  aarch64-apple-darwin
  aarch64-pc-windows-msvc
  aarch64-unknown-linux-gnu
  x86_64-apple-darwin
  x86_64-pc-windows-msvc
  x86_64-unknown-linux-gnu
  x86_64-unknown-linux-musl
)

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
gh api "repos/braintrustdata/bt/releases/tags/v$version" >"$tmp/release.json"
[[ "$(jq -r '.draft or .prerelease' "$tmp/release.json")" == false ]] || {
  echo "v$version is a draft or pre-release" >&2
  exit 1
}

entries="{}"
for target in "${targets[@]}"; do
  case "$target" in *windows*) name="bt-$target.zip" ;; *) name="bt-$target.tar.gz" ;; esac
  url="https://github.com/braintrustdata/bt/releases/download/v$version/$name"
  curl -fsSL --retry 3 -o "$tmp/$name" "$url"
  actual="$(sha256sum <"$tmp/$name" 2>/dev/null | awk '{print $1}' || shasum -a 256 <"$tmp/$name" | awk '{print $1}')"
  published="$(curl -fsSL --retry 3 "$url.sha256" | awk '{print $1}')"
  digest="$(jq -r --arg n "$name" '.assets[] | select(.name == $n) | .digest // ""' "$tmp/release.json")"
  if [[ "$actual" != "$published" ]]; then
    echo "$name: downloaded $actual but $name.sha256 says $published" >&2
    exit 1
  fi
  if [[ -n "$digest" && "$digest" != "sha256:$actual" ]]; then
    echo "$name: downloaded $actual but GitHub's digest is $digest" >&2
    exit 1
  fi
  echo "$name $actual"
  entries="$(jq --arg t "$target" --arg h "$actual" '. + {($t): $h}' <<<"$entries")"
  rm -f "$tmp/$name"
done

# The default only moves forward: adding an older version keeps the current default.
current="$(jq -r .default "$file")"
newest="$(printf '%s\n%s\n' "$current" "$version" | sort -V | tail -n 1)"
jq --indent 2 -S --arg v "$version" --arg d "$newest" --argjson e "$entries" \
  '.default = $d | .versions[$v] = $e' "$file" >"$tmp/checksums.json"
mv "$tmp/checksums.json" "$file"
echo "added bt $version; checksums.json defaults to bt $newest"
