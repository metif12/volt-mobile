#!/usr/bin/env bash
# Copyright (c) 2026 Alexander Medvednikov.
# Use of this source code is governed by the GNU General Public License
# version 3, which can be found in the LICENSE file.

set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
apk="${1:-$script_dir/build/volt-release.apk}"
notes="${2:-Volt for Android update.}"
universal="${3:-$(dirname -- "$apk")/volt-release-universal.apk}"
repo=vlang/volt-android-releases
origin=https://app.volt.im
assets="https://github.com/$repo/releases/latest/download"
source "$script_dir/release-size.sh"

release_dir=$(mktemp -d "${TMPDIR:-/tmp}/volt-apk-publish.XXXXXX")
trap 'rm -rf "$release_dir"' EXIT
arm="$release_dir/volt-release-arm.apk"
# Keep the original asset name universal so a release remains installable
# through the old /apk redirect until nginx switches to the new routes.
all_arches="$release_dir/volt-release.apk"
telegram_name=telegram-music.js
telegram_digest_path=assets/telegram-music/sha256
telegram_config_path=assets/telegram-music/config.json
cp "$apk" "$arm"
cp "$universal" "$all_arches"
check_release_apk_size "$arm" arm
check_release_apk_size "$all_arches" universal

extra_assets=()
telegram_digest=$(unzip -p "$arm" "$telegram_digest_path" 2>/dev/null || true)
[[ "$telegram_digest" == "$(unzip -p "$all_arches" "$telegram_digest_path" 2>/dev/null || true)" ]] || {
	echo 'The APKs must use the same Telegram importer runtime' >&2
	exit 1
}
if [[ -n "$telegram_digest" ]]; then
	telegram_config=$(unzip -p "$arm" "$telegram_config_path" 2>/dev/null || true)
	[[ "$telegram_config" == "$(unzip -p "$all_arches" "$telegram_config_path" 2>/dev/null || true)" ]] || {
		echo 'The APKs must use the same Telegram application configuration' >&2
		exit 1
	}
	engine="$(dirname -- "$apk")/$telegram_name"
	[[ -f "$engine" && "$(openssl dgst -sha256 -binary "$engine" | openssl base64 -A)" == "$telegram_digest" ]] || {
		echo "Missing or mismatched Telegram importer runtime: $engine" >&2
		exit 1
	}
	cp "$engine" "$release_dir/$telegram_name"
	extra_assets+=("$release_dir/$telegram_name")
fi

sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
if [[ ! -d "$sdk" && -z "${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}" ]]; then
	sdk="$HOME/Android/Sdk"
fi
if [[ -z "${JAVA_HOME:-}" && -x /opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home/bin/java ]]; then
	export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
fi
tools=$(find "$sdk/build-tools" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -1)
[[ -x "$tools/aapt" && -x "$tools/apksigner" ]] || { echo 'Android SDK build-tools are required' >&2; exit 1; }

version_code() {
	local badging code
	badging=$("$tools/aapt" dump badging "$1") || return
	code=$(sed -n "s/^package: name='im\.volt\.android' versionCode='\([0-9][0-9]*\)'.*/\1/p" <<< "$badging")
	[[ "$code" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid Volt APK package or versionCode in $1" >&2; return 1; }
	printf '%s\n' "$code"
}

signer_digests() {
	local certificates digests
	certificates=$("$tools/apksigner" verify --print-certs "$1") || return
	digests=$(sed -n 's/^Signer #[0-9][0-9]* certificate SHA-256 digest: //p' <<< "$certificates" | sort)
	[[ -n "$digests" ]] || { echo "No APK signing certificates found in $1" >&2; return 1; }
	printf '%s\n' "$digests"
}

apk_abis() {
	"$tools/aapt" dump badging "$1" | awk -F"'" '/^native-code:/ {for (i=2; i<NF; i+=2) print $i}' | LC_ALL=C sort
}

redirect_url() {
	curl -fsS --max-time 15 -H 'Cache-Control: no-cache' -o /dev/null -w '%{redirect_url}' "$@"
}

routes_ready() {
	local host
	for host in "$origin" https://volt.im; do
		[[ "$(redirect_url "$host/apk")" == "$assets/volt-release-arm.apk" &&
			"$(redirect_url "$host/apk-universal")" == "$assets/volt-release.apk" &&
			"$(redirect_url -A 'Dalvik/2.1.0' "$host/apk")" == "$assets/volt-release.apk" &&
			"$(redirect_url -A 'Dalvik/2.1.0' "$host/apk?abi=arm")" == "$assets/volt-release-arm.apk" ]] || return 1
	done
}

install_routes() {
	local dir="${DEPLOY_DIR:-/var/www/voltim}" server="${DEPLOY_SERVER:-volt}" encoded
	local deploy="${VOLT_SERVER_DIR:-$script_dir/../../volt.im}/deploy"
	[[ -f "$deploy/activate-android-downloads.sh" ]] || { echo "volt.im server checkout not found (set VOLT_SERVER_DIR)" >&2; return 1; }
	[[ "$dir" =~ ^/[a-zA-Z0-9_./-]+$ ]] || { echo 'Invalid deployment directory' >&2; return 1; }
	encoded=$(base64 < "$deploy/nginx-android-releases.conf" | tr -d '\n')
	ssh "$server" bash -s -- "$dir-deployments/release.lock" "$encoded" < "$deploy/activate-android-downloads.sh"
}

[[ "$(apk_abis "$arm")" == $'arm64-v8a\narmeabi-v7a' ]] || { echo 'The ARM APK must contain arm64-v8a and armeabi-v7a' >&2; exit 1; }
[[ "$(apk_abis "$all_arches")" == $'arm64-v8a\narmeabi-v7a\nx86_64' ]] || { echo 'The universal APK must contain arm64-v8a, armeabi-v7a and x86_64' >&2; exit 1; }
version=$(version_code "$arm")
universal_version=$(version_code "$all_arches")
[[ "$version" == "$universal_version" ]] || { echo 'The APKs must have the same versionCode' >&2; exit 1; }
signers=$(signer_digests "$arm")
universal_signers=$(signer_digests "$all_arches")
[[ "$signers" == "$universal_signers" ]] || { echo 'The APKs must have the same signing certificate' >&2; exit 1; }

# Compare against the latest published APK, including releases before apk-version existed.
gh release download --repo "$repo" --pattern volt-release.apk --output "$release_dir/current.apk"
current_version=$(version_code "$release_dir/current.apk")
current_signers=$(signer_digests "$release_dir/current.apk")
[[ "$version" -ge "$current_version" ]] || { echo "APK versionCode must be at least $current_version" >&2; exit 1; }
[[ "$signers" == "$current_signers" ]] || { echo 'APK signing certificate differs from the published release' >&2; exit 1; }

if [[ "$version" == "$current_version" ]]; then
	# Permit retrying route activation after a successful upload.
	cmp -s "$all_arches" "$release_dir/current.apk" &&
		gh release download "android-$version" --repo "$repo" --pattern volt-release-arm.apk --output "$release_dir/current-arm.apk" &&
		cmp -s "$arm" "$release_dir/current-arm.apk" || { echo 'A different APK is already published for this versionCode' >&2; exit 1; }
	if [[ -n "$telegram_digest" ]]; then
		gh release download "android-$version" --repo "$repo" --pattern "$telegram_name" --output "$release_dir/current.js"
		cmp -s "$engine" "$release_dir/current.js" || { echo 'A different Telegram importer runtime is published' >&2; exit 1; }
	fi
else
	printf '%s\n' "$version" > "$release_dir/apk-version.txt"
	gh release create "android-$version" --repo "$repo" --latest \
		--title "Volt for Android · $(date -u +%F)" --notes "$notes" \
		"$arm" "$all_arches" "$release_dir/apk-version.txt" ${extra_assets[@]+"${extra_assets[@]}"}
fi

if ! routes_ready; then
	install_routes
fi

if [[ -n "$telegram_digest" ]]; then
	telegram_url="https://github.com/$repo/releases/download/android-$version/$telegram_name"
	curl -fsSL --retry 3 --max-time 60 "$telegram_url" -o "$release_dir/live.js"
	cmp -s "$release_dir/$telegram_name" "$release_dir/live.js"
fi

# Confirm the installed app can see the new version and download this exact APK.
for attempt in {1..6}; do
	if offered=$(curl -fsSL --max-time 15 -H 'Cache-Control: no-cache' "$origin/apk-version") &&
		[[ "$offered" == "$version" ]] &&
		curl -fsSL --max-time 90 -H 'Cache-Control: no-cache' "$origin/apk" -o "$release_dir/live-arm.apk" &&
		cmp -s "$arm" "$release_dir/live-arm.apk" &&
		curl -fsSL --max-time 90 -H 'Cache-Control: no-cache' "$origin/apk-universal" -o "$release_dir/live-universal.apk" &&
		cmp -s "$all_arches" "$release_dir/live-universal.apk" && routes_ready; then
		echo "Android update $version is live at $origin/apk and $origin/apk-universal"
		exit 0
	fi
	if [[ "$attempt" -lt 6 ]]; then sleep 5; fi
done
echo "Published Android $version on GitHub, but the live update endpoints could not be verified" >&2
exit 1
