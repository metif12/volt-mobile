#!/usr/bin/env bash
set -euo pipefail

repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$repo/mobile/android/release-size.sh"

usage() {
	echo 'Usage: ./deployapk.sh [--apk FILE] [release notes]'
	echo 'Build and publish a Volt release APK, or publish an existing APK within the release size limit.'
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
[[ $# -le 1 && "${1:-}" != --* ]] || { usage >&2; exit 1; }
notes="${1:-Volt for Android update.}"

if [[ -n "$apk" ]]; then
	check_release_apk_size "$apk"
	exec "$repo/mobile/android/publish.sh" "$apk" "$notes"
fi

cd "$repo"

# Build only integrated changes. Bump the manifest in the release checkout.
release_dir=$(mktemp -d "${TMPDIR:-/tmp}/volt-apk-deploy.XXXXXX")
source_dir="$release_dir/source"
shared_apk="$repo/mobile/android/build/volt-release.apk"
staged_apk=
cleanup() {
	if [[ -f "$source_dir/.git" ]]; then
		git worktree remove --force "$source_dir"
	fi
	if [[ -n "$staged_apk" ]]; then
		rm -f "$staged_apk"
	fi
	rm -rf "$release_dir"
}
trap cleanup EXIT

latest=$(curl -fsSL --max-time 30 -H 'Cache-Control: no-cache' https://app.volt.im/apk-version)
[[ "$latest" =~ ^[1-9][0-9]{0,9}$ ]] || { echo 'Invalid published Android version code' >&2; exit 1; }
git worktree add --detach "$source_dir" refs/heads/master
manifest="$source_dir/mobile/android/java/AndroidManifest.xml"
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

(cd "$source_dir" && unset VOLT_DEV VOLT_ARCHS && mobile/android/build.sh release)
apk="$source_dir/mobile/android/build/volt-release.apk"
check_release_apk_size "$apk"
mkdir -p "$(dirname -- "$shared_apk")"
staged_apk=$(mktemp "$shared_apk.XXXXXX")
cp -p "$apk" "$staged_apk"
mv -f "$staged_apk" "$shared_apk"
echo "Updated $shared_apk"
"$source_dir/mobile/android/publish.sh" "$apk" "$notes"
