#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
apk="${1:-$script_dir/build/volt-release.apk}"
notes="${2:-Volt for Android update.}"
repo=vlang/volt-android-releases
source "$script_dir/release-size.sh"

release_dir=$(mktemp -d "${TMPDIR:-/tmp}/volt-apk-publish.XXXXXX")
trap 'rm -rf "$release_dir"' EXIT
cp "$apk" "$release_dir/volt-release.apk"
check_release_apk_size "$release_dir/volt-release.apk"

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

version=$(version_code "$release_dir/volt-release.apk")
signers=$(signer_digests "$release_dir/volt-release.apk")

# Compare against the latest published APK, including releases before apk-version existed.
gh release download --repo "$repo" --pattern volt-release.apk --output "$release_dir/current.apk"
current_version=$(version_code "$release_dir/current.apk")
current_signers=$(signer_digests "$release_dir/current.apk")
[[ "$version" -gt "$current_version" ]] || { echo "APK versionCode must be greater than $current_version" >&2; exit 1; }
[[ "$signers" == "$current_signers" ]] || { echo 'APK signing certificate differs from the published release' >&2; exit 1; }

printf '%s\n' "$version" > "$release_dir/apk-version.txt"
# gh uploads both assets before making the release public.
gh release create "android-$version" --repo "$repo" --latest \
	--title "Volt for Android · $(date -u +%F)" --notes "$notes" \
	"$release_dir/volt-release.apk" "$release_dir/apk-version.txt"

# Confirm the installed app can see the new version and download this exact APK.
origin=https://app.volt.im
for attempt in {1..6}; do
	if offered=$(curl -fsSL --max-time 15 -H 'Cache-Control: no-cache' "$origin/apk-version") &&
		[[ "$offered" == "$version" ]] &&
		curl -fsSL --max-time 90 -H 'Cache-Control: no-cache' "$origin/apk" -o "$release_dir/live.apk" &&
		cmp -s "$release_dir/volt-release.apk" "$release_dir/live.apk"; then
		echo "Android update $version is live at $origin/apk"
		exit 0
	fi
	if [[ "$attempt" -lt 6 ]]; then sleep 5; fi
done
echo "Published Android $version on GitHub, but the live update endpoints could not be verified" >&2
exit 1
