#!/usr/bin/env bash
# Copyright (c) 2026 Alexander Medvednikov.
# Use of this source code is governed by the GNU General Public License
# version 3, which can be found in the LICENSE file.

# Copies the files the app shares with the volt.im web client into this
# repository. The call page embeds app/voice_call.js and messages embed
# app/emoji_shortcodes.json at compile time.
#
#   scripts/sync-server-files.sh          copy from the server checkout
#   scripts/sync-server-files.sh --check  fail if the copies differ
#
# The server checkout is VOLT_SERVER_DIR, or ../volt.im next to this repository.
set -euo pipefail

repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
server_dir="${VOLT_SERVER_DIR:-$repo/../volt.im}"
files=('static/voice_call.js app/voice_call.js' 'static/emoji_shortcodes.json app/emoji_shortcodes.json')
check=0
case "${1:-}" in
	'') ;;
	--check) check=1 ;;
	*) echo "usage: $0 [--check]" >&2; exit 1 ;;
esac
[[ -d "$server_dir/static" ]] || { echo "volt.im server checkout not found at $server_dir (set VOLT_SERVER_DIR)" >&2; exit 1; }

status=0
for pair in "${files[@]}"; do
	read -r source target <<< "$pair"
	if (( check )); then
		cmp -s "$server_dir/$source" "$repo/$target" ||
			{ echo "$target differs from volt.im $source; run scripts/sync-server-files.sh" >&2; status=1; }
	else
		cp "$server_dir/$source" "$repo/$target"
	fi
done
exit "$status"
