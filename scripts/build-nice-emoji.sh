#!/usr/bin/env bash
# Copyright (c) 2026 Alexander Medvednikov.
# Use of this source code is governed by the GNU General Public License
# version 3, which can be found in the LICENSE file.

# Builds the Android "nice emoji" pack from an emoji image archive.
#
#   scripts/build-nice-emoji.sh SOURCE.zip OUTPUT.zip
#
# SOURCE.zip holds PNGs named by code point (1f601.png, 2764-fe0f.png) in any
# folder. OUTPUT.zip holds them as WebP at its root. Upload it to
# /var/www/voltim/static/emoji/ and update the size and SHA-256 in
# mobile/android/java/src/io/v/android/VoltEmoji.java.
set -euo pipefail
[[ $# -eq 2 ]] || { echo "usage: $0 SOURCE.zip OUTPUT.zip" >&2; exit 1; }
command -v cwebp >/dev/null || { echo 'Install cwebp from libwebp' >&2; exit 1; }
source_zip="$(cd -- "$(dirname -- "$1")" && pwd)/$(basename -- "$1")"
output="$(cd -- "$(dirname -- "$2")" && pwd)/$(basename -- "$2")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/src" "$work/out"
unzip -q "$source_zip" -d "$work/src"
count=0
while IFS= read -r -d '' png; do
	name=$(basename -- "$png" .png)
	[[ "$name" =~ ^[0-9a-f]{1,6}(-[0-9a-f]{1,6})*$ ]] || continue
	target="$work/out/$name.webp"
	[[ ! -e "$target" ]] || { echo "Duplicate emoji name: $name" >&2; exit 1; }
	: > "$target"
	printf '%s\0%s\0' "$png" "$target"
	count=$((count + 1))
done < <(find "$work/src" -name '*.png' -type f -print0) > "$work/images"
(( count > 0 )) || { echo 'No emoji PNGs found' >&2; exit 1; }
xargs -0 -n 2 -P 8 bash -c 'cwebp -quiet -q 90 -alpha_q 100 -m 6 "$1" -o "$2"' _ < "$work/images"
while IFS= read -r -d '' notice; do
	cp -- "$notice" "$work/out/"
done < <(find "$work/src" -type f -path '*/source/*.txt' -print0)
# Fixed timestamps and order keep the archive reproducible.
export TZ=UTC LC_ALL=C
find "$work/out" -exec touch -t 202601010000 {} +
(cd "$work/out" && find . -type f | sed 's|^\./||' | sort | zip -q -X -0 -@ "$work/pack.zip")
mv -- "$work/pack.zip" "$output"
echo "$count emoji -> $output ($(wc -c < "$output" | tr -d ' ') bytes, sha256 $(shasum -a 256 "$output" | cut -d' ' -f1))"
