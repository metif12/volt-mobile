#!/usr/bin/env bash
# Copyright (c) 2026 Alexander Medvednikov.
# Use of this source code is governed by the GNU General Public License
# version 3, which can be found in the LICENSE file.

# Build the WebView runtime and record the digest Android verifies before running it.
set -euo pipefail
source_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
assets="${1:?Missing Android asset directory}"
engine="${2:?Missing output script path}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp "$source_dir"/{package.json,package-lock.json,main.js,import.js,translations.js} "$work/"
(cd "$work" && npm ci --ignore-scripts --no-audit --no-fund >/dev/null)
(cd "$work" && node_modules/.bin/esbuild main.js --bundle --minify --target=chrome94 \
	--format=iife --loader:.wasm=binary --outfile="$engine")
(
	cd "$work"
	find node_modules -type f \( -iname LICENSE -o -iname LICENSE.md -o -iname LICENSE.txt \) -print | LC_ALL=C sort |
	while IFS= read -r license; do
		printf '\n/* %s\n' "$license"
		sed 's|\*/|* /|g' "$license"
		printf '\n*/\n'
	done
) >> "$engine"
mkdir -p "$assets"
cp "$source_dir/index.html" "$assets/"
openssl dgst -sha256 -binary "$engine" | openssl base64 -A > "$assets/sha256"
printf '\n' >> "$assets/sha256"
