#!/usr/bin/env bash
set -euo pipefail

version=${1:?missing release version}
release=${2:?missing release directory}
output=${3:?missing output directory}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid version" >&2; exit 1; }
root=$(cd "$(dirname "$0")/.." && pwd)
name="keqdroid-$version-linux-x64.tar.gz"
archive="$release/$name"
sums="$release/SHA256SUMS"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
base64 -d "$sums.sig" > "$work/sig"
verified=no
while read -r key; do
  {
    printf '\x30\x2a\x30\x05\x06\x03\x2b\x65\x70\x03\x21\x00'
    printf '%s' "$key" | base64 -d
  } > "$work/key.der"
  if openssl pkeyutl -verify -pubin -keyform DER -inkey "$work/key.der" \
      -rawin -in "$sums" -sigfile "$work/sig" >/dev/null; then
    verified=yes
    break
  fi
done < <(sed -nE "/publicKeys = /,/\\];/s/^[[:space:]]*'([A-Za-z0-9+\\/]{43}=)',?$/\\1/p" \
  "$root/lib/services/release_signature.dart")
[[ $verified == yes ]] || { echo "Invalid SHA256SUMS signature" >&2; exit 1; }

expected=$(awk -v file="$name" '$2 == file || $2 == "*" file { print tolower($1) }' "$sums")
actual=$(sha256sum < "$archive")
[[ $expected == "${actual%% *}" ]] || { echo "Checksum mismatch for $name" >&2; exit 1; }

mkdir "$output"
cp -R "$root/tool/gentoo/." "$output/"
package="$output/net-vpn/keqdroid-bin"
ebuilds=("$package"/keqdroid-bin-*.ebuild)
[[ ${#ebuilds[@]} == 1 && -f ${ebuilds[0]} ]] || { echo "Expected one base ebuild" >&2; exit 1; }
target="$package/keqdroid-bin-$version.ebuild"
if [[ ${ebuilds[0]} != "$target" ]]; then
  mv "${ebuilds[0]}" "$target"
fi
bash -n "$target"
size=$(stat -c %s "$archive")
blake=$(b2sum < "$archive")
sha=$(sha512sum < "$archive")
printf 'DIST %s %s BLAKE2B %s SHA512 %s\n' "$name" "$size" "${blake%% *}" "${sha%% *}" > "$package/Manifest"
