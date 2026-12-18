#!/usr/bin/env bash
# Copyright (c) 2026 Alexander Medvednikov.
# Use of this source code is governed by the GNU General Public License
# version 3, which can be found in the LICENSE file.

set -euo pipefail

repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$repo/android/release-size.sh"

usage() {
	echo 'Usage: ./deployapk.sh [--apk ARM_APK [--universal-apk UNIVERSAL_APK]] [release notes]'
	echo 'Build and publish the ARM and universal APKs, or publish an existing pair.'
}

apk=
case "${1:-}" in
	--help|-h) usage; exit 0 ;;
	--apk)
		[[ $# -ge 2 ]] || { usage >&2; exit 1; }
		apk="$2"
		shift 2
		[[ -f "$apk" ]] || { echo "APK not found: $apk" >&2; exit 1; }
		;;
esac
if [[ -n "$apk" ]]; then
	universal="$(dirname -- "$apk")/volt-release-universal.apk"
	if [[ "${1:-}" == --universal-apk ]]; then
		[[ $# -ge 2 ]] || { usage >&2; exit 1; }
		universal="$2"
		shift 2
	fi
	[[ -f "$universal" ]] || { echo "Universal APK not found: $universal" >&2; exit 1; }
fi
[[ $# -le 1 && "${1:-}" != --* ]] || { usage >&2; exit 1; }
notes="${1:-Volt for Android update.}"

# Release from the committed master of the volt.im server repository too: it
# provides the chat emotes, the shared voice call script and emoji shortcodes,
# the video codec script and the nginx download routes.
server_repo="${VOLT_SERVER_REPO:-$repo/../volt.im}"
git -C "$server_repo" rev-parse --verify --quiet refs/heads/master >/dev/null ||
	{ echo "volt.im server repository not found at $server_repo (set VOLT_SERVER_REPO)" >&2; exit 1; }
server_dir=$(mktemp -d "${TMPDIR:-/tmp}/volt-apk-server.XXXXXX")
git -C "$server_repo" archive refs/heads/master static/img/emotes static/voice_call.js static/emoji_shortcodes.txt \
	static/video-codec-notice.txt static/video-encoder.js \
	scripts/prepare-video-codec.sh deploy/nginx-android-releases.conf deploy/activate-android-downloads.sh |
	tar -x -C "$server_dir"
export VOLT_SERVER_DIR="$server_dir"

if [[ -n "$apk" ]]; then
	check_release_apk_size "$apk" arm
	check_release_apk_size "$universal" universal
	trap 'rm -rf "$server_dir"' EXIT
	"$repo/android/publish.sh" "$apk" "$notes" "$universal"
	exit
fi

cd "$repo"

# Build only integrated changes. Bump the manifest in the release checkout.
release_dir=$(mktemp -d "${TMPDIR:-/tmp}/volt-apk-deploy.XXXXXX")
source_dir="$release_dir/source"
shared_apk="$repo/android/build/volt-release.apk"
shared_universal="$repo/android/build/volt-release-universal.apk"
shared_telegram="$repo/android/build/telegram-music.js"
staged_apk=
staged_universal=
staged_telegram=
cleanup() {
	if [[ -f "$source_dir/.git" ]]; then
		git worktree remove --force "$source_dir"
	fi
	if [[ -n "$staged_apk" ]]; then
		rm -f "$staged_apk"
	fi
	if [[ -n "$staged_universal" ]]; then
		rm -f "$staged_universal"
	fi
	if [[ -n "$staged_telegram" ]]; then
		rm -f "$staged_telegram"
	fi
	rm -rf "$release_dir" "$server_dir"
}
trap cleanup EXIT

latest=$(curl -fsSL --max-time 30 -H 'Cache-Control: no-cache' https://app.volt.im/apk-version)
[[ "$latest" =~ ^[1-9][0-9]{0,9}$ ]] || { echo 'Invalid published Android version code' >&2; exit 1; }
git worktree add --detach "$source_dir" refs/heads/master
manifest="$source_dir/android/java/AndroidManifest.xml"
code=$(sed -n 's/.*android:versionCode="\([0-9][0-9]*\)".*/\1/p' "$manifest")
name=$(sed -n 's/.*android:versionName="\([^"]*\)".*/\1/p' "$manifest")
[[ "$code" =~ ^[1-9][0-9]{0,9}$ ]] || { echo 'Invalid Android manifest version code' >&2; exit 1; }
if (( code <= latest )); then
	[[ "$name" =~ ^([0-9]+\.[0-9]+\.)([0-9]+)$ ]] ||
		{ echo 'Automatic release versioning expects a major.minor.patch version name' >&2; exit 1; }
	next=$((latest + 1))
	next_name="${BASH_REMATCH[1]}$((10#${BASH_REMATCH[2]} + next - code))"
	sed -e "s/android:versionCode=\"$code\"/android:versionCode=\"$next\"/" \
		-e "s/android:versionName=\"$name\"/android:versionName=\"$next_name\"/" \
		"$manifest" > "$release_dir/AndroidManifest.xml"
	mv "$release_dir/AndroidManifest.xml" "$manifest"
fi

(cd "$source_dir" && scripts/sync-server-files.sh --check)
# A V binary older than its vlib can generate C that calls functions it never
# defines, and the APK then fails to load libvolt. Rebuild V when its binary
# was compiled from a different commit than the checked-out vlib.
v_exe=$(command -v v) || { echo 'V not found on PATH' >&2; exit 1; }
v_root=$(dirname -- "$(readlink -f -- "$v_exe")")
v_built=$(v version | awk '{print $NF}')
v_head=$(git -C "$v_root" rev-parse HEAD)
if [[ ! "$v_built" =~ ^[0-9a-f]{7,}$ || "$v_head" != "$v_built"* ]]; then
	echo "Rebuilding V: binary is from ${v_built:-unknown}, $v_root is at ${v_head:0:7}"
	(cd "$v_root" && ./v self)
	v_built=$(v version | awk '{print $NF}')
	[[ "$v_built" =~ ^[0-9a-f]{7,}$ && "$v_head" == "$v_built"* ]] ||
		{ echo "V is still out of date after v self ($v_built, expected ${v_head:0:7})" >&2; exit 1; }
fi
(cd "$source_dir" && unset VOLT_DEV VOLT_ARCHS && android/build.sh release && android/build.sh release-universal)
apk="$source_dir/android/build/volt-release.apk"
universal="$source_dir/android/build/volt-release-universal.apk"
check_release_apk_size "$apk" arm
check_release_apk_size "$universal" universal
mkdir -p "$(dirname -- "$shared_apk")"
staged_apk=$(mktemp "$shared_apk.XXXXXX")
staged_universal=$(mktemp "$shared_universal.XXXXXX")
staged_telegram=$(mktemp "$shared_telegram.XXXXXX")
cp -p "$apk" "$staged_apk"
cp -p "$universal" "$staged_universal"
cp -p "$(dirname -- "$apk")/telegram-music.js" "$staged_telegram"
mv -f "$staged_apk" "$shared_apk"
mv -f "$staged_universal" "$shared_universal"
mv -f "$staged_telegram" "$shared_telegram"
echo "Updated $shared_apk"
echo "Updated $shared_universal"
"$source_dir/android/publish.sh" "$apk" "$notes" "$universal"
