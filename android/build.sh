#!/usr/bin/env bash
# Copyright (c) 2026 Alexander Medvednikov.
# Use of this source code is governed by the GNU General Public License
# version 3, which can be found in the LICENSE file.

# Builds the Volt Android APK from the shared ui app in app/.
#
#   ./build.sh            debug APK (arm64-v8a + x86_64)  -> build/volt.apk
#   ./build.sh release    optimized ARM APK                -> build/volt-release.apk
#   ./build.sh release-universal  optimized ARM + x86_64    -> build/volt-release-universal.apk
#   ./build.sh run        debug APK, installed and launched on a device
#
# VOLT_DEV=1 talks to http://localhost:8077 (use `adb reverse tcp:8077
# tcp:8077` and `adb reverse tcp:8087 tcp:8087` for a device). VOLT_ARCHS
# overrides the ABIs, e.g. VOLT_ARCHS=arm64-v8a.
#
# Needs V, vab (`v install vab && v ~/.vmodules/vab`), CMake, a JDK 17, and the
# Android SDK with an NDK, build-tools and a platform (Android Studio's SDK at
# ~/Library/Android/sdk is found automatically), and Node.js with npm.
# Release builds also need cwebp. Telegram import needs Volt's
# TELEGRAM_API_ID and TELEGRAM_API_HASH.
#
# The chat emotes and the video codec script come from a checkout of the
# volt.im server repository: VOLT_SERVER_DIR, or ../volt.im next to this one.
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
app_dir="$(cd -- "$script_dir/../app" && pwd)"
out_dir="$script_dir/build"
server_dir="${VOLT_SERVER_DIR:-$script_dir/../../volt.im}"
[ -d "$server_dir/static/img/emotes" ] || { echo "volt.im server checkout not found at $server_dir (set VOLT_SERVER_DIR)" >&2; exit 1; }
mode="${1:-debug}"
source "$script_dir/release-size.sh"

find_vab() {
	if command -v vab >/dev/null 2>&1; then
		command -v vab
	elif [ -x "$HOME/.vmodules/vab/vab" ]; then
		echo "$HOME/.vmodules/vab/vab"
	else
		echo "vab not found: v install vab && v ~/.vmodules/vab" >&2
		exit 1
	fi
}

if [ -z "${ANDROID_SDK_ROOT:-}" ]; then
	for candidate in "${ANDROID_HOME:-}" "$HOME/Library/Android/sdk" "$HOME/Android/Sdk" /usr/local/lib/android/sdk; do
		if [ -n "$candidate" ] && [ -d "$candidate" ]; then
			export ANDROID_SDK_ROOT="$candidate"
			break
		fi
	done
fi
if [ -z "${ANDROID_NDK_ROOT:-}" ] && [ -d "${ANDROID_SDK_ROOT:-}/ndk" ]; then
	ndk="$(ls -d "$ANDROID_SDK_ROOT"/ndk/* 2>/dev/null | sort -V | tail -1)"
	[ -n "$ndk" ] && export ANDROID_NDK_ROOT="$ndk"
fi
if [ -z "${JAVA_HOME:-}" ] || [ ! -x "${JAVA_HOME}/bin/javac" ]; then
	for candidate in \
		/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home \
		/usr/local/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home \
		/usr/lib/jvm/java-17-openjdk-amd64; do
		if [ -x "$candidate/bin/javac" ]; then
			export JAVA_HOME="$candidate"
			break
		fi
	done
fi
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"

vab="$(find_vab)"
version_code=$(sed -n 's/.*android:versionCode="\([0-9][0-9]*\)".*/\1/p' "$script_dir/java/AndroidManifest.xml")
[[ "$version_code" =~ ^[1-9][0-9]*$ ]] || { echo 'Invalid Android manifest versionCode' >&2; exit 1; }
v_flags=(-f '-enable-globals' -f '-d ui_headless' -f '-gc vgc')
case "${VOLT_DEV:-}" in
	1 | true | yes | on) v_flags+=(-f '-d volt_dev') ;;
esac

archs="${VOLT_ARCHS:-arm64-v8a,x86_64}"
output="$out_dir/volt.apk"
vab_command=("$vab")
extra=()
case "$mode" in
	debug | run) ;;
	release | release-universal)
		command -v cwebp >/dev/null || { echo 'Install cwebp from libwebp to build Android releases' >&2; exit 1; }
		archs=arm64-v8a,armeabi-v7a
		variant=arm
		emote_encoding=(-m 6 -q 70 -alpha_filter best -resize 128 0)
		output="$out_dir/volt-release.apk"
		if [[ "$mode" == release-universal ]]; then
			archs+=,x86_64
			variant=universal
			emote_encoding=(-m 6 -q 81 -resize 256 0)
			output="$out_dir/volt-release-universal.apk"
		fi
		archs="${VOLT_ARCHS:-$archs}"
		# vab consumes -prod to select native optimization; V needs it as well.
		# vab has no linker flag option and its cache does not track Clang's environment.
		extra+=(-prod --nocache)
		;;
	*)
		echo "usage: $0 [debug|release|release-universal|run]" >&2
		exit 1
		;;
esac

telegram_api_id="${TELEGRAM_API_ID:-}"
telegram_api_hash="${TELEGRAM_API_HASH:-}"
unset TELEGRAM_API_ID TELEGRAM_API_HASH
if [[ -n "$telegram_api_id" || -n "$telegram_api_hash" ]]; then
	if ! [[ "$telegram_api_id" =~ ^[1-9][0-9]{0,9}$ && "$telegram_api_hash" =~ ^[a-fA-F0-9]{32}$ ]] ||
		(( telegram_api_id > 2147483647 )); then
		echo 'Set TELEGRAM_API_ID and TELEGRAM_API_HASH to the credentials issued to the Volt application.' >&2
		exit 1
	fi
fi

mkdir -p "$out_dir"
package_inputs=$(mktemp -d "$out_dir/package-inputs.XXXXXX")
link_inputs=
trap 'rm -rf "$package_inputs" ${link_inputs:+"$link_inputs"}' EXIT
if [[ "$mode" == release* ]]; then
	release_sdk="$package_inputs/sdk"
	bash "$script_dir/release-sdk.sh" "${ANDROID_SDK_ROOT:?Set ANDROID_SDK_ROOT to your Android SDK}" "$release_sdk"
	# Clang splits these edits on spaces, so stage the map at a space-free path.
	link_inputs=$(mktemp -d /tmp/volt-android-link.XXXXXX)
	cp "$script_dir/libvolt.map" "$link_inputs/libvolt.map"
	# Packed Android relocations work from API 23. Volt requires API 24.
	native_size_flags='+-Oz +-flto=thin +--start-no-unused-arguments'
	# --no-undefined fails the link, not the app launch, when the C refers to a
	# symbol nothing defines, as a V binary older than its vlib can generate.
	native_size_flags+=" +-Wl,--strip-all,--gc-sections,--no-undefined,--pack-dyn-relocs=android,--version-script=$link_inputs/libvolt.map"
	native_size_flags+=' +--end-no-unused-arguments'
	vab_command=(env "ANDROID_SDK_ROOT=$release_sdk" "ANDROID_HOME=$release_sdk"
		"VFLAGS=-prod${VFLAGS:+ $VFLAGS}" "CCC_OVERRIDE_OPTIONS=${CCC_OVERRIDE_OPTIONS:-#} $native_size_flags" "$vab")
fi
staged_apk="$package_inputs/$(basename -- "$output")"
java_overrides="$package_inputs/java"
video_assets="$package_inputs/video-assets"
emote_assets="$package_inputs/emote-assets"
telegram_assets="$package_inputs/telegram-assets"
telegram_engine="$package_inputs/telegram-music.js"
transcription="$package_inputs/transcription"
cp -R "$script_dir/java" "$java_overrides"
# Backport screen-off playback support in the staged copy of ui's player.
# UI2_DIR is the old name of UI_DIR and is still accepted.
ui_dir="${UI_DIR:-${UI2_DIR:-$HOME/.vmodules/ui}}"
[ -d "$ui_dir/android/java/io/v/ui" ] || { echo "ui's Android classes not found in $ui_dir (set UI_DIR)" >&2; exit 1; }
mkdir -p "$java_overrides/src/io/v"
cp -R "$ui_dir/android/java/io/v/ui" "$java_overrides/src/io/v/ui"
patch -s -d "$java_overrides" -p1 < "$script_dir/ui-audio-wake-mode.patch"
mkdir -p "$java_overrides/res/raw" "$video_assets" "$emote_assets/emotes"
for emote in "$server_dir"/static/img/emotes/*.webp; do
	asset="$emote_assets/emotes/${emote##*/}"
	# Standalone emotes render at up to 100 dp. Encode for each APK's size budget.
	if [[ "$mode" == release* ]] && cwebp -quiet "${emote_encoding[@]}" "$emote" -o "$asset" &&
		[[ $(wc -c < "$asset") -lt $(wc -c < "$emote") ]]; then
		continue
	fi
	cp "$emote" "$asset"
done
cp "$app_dir/emoji_shortcodes.txt" "$emote_assets/"
sed '/^#/d' "$app_dir/isrg_roots.pem" > "$java_overrides/res/raw/volt_isrg_root.pem"
"$server_dir/scripts/prepare-video-codec.sh" "$video_assets" --android
"$script_dir/telegram/build.sh" "$telegram_assets/telegram-music" "$telegram_engine"
if [[ -n "$telegram_api_id" ]]; then
	printf '{"apiId":%s,"apiHash":"%s"}\n' "$telegram_api_id" "$telegram_api_hash" > "$telegram_assets/telegram-music/config.json"
fi
if [[ "$mode" != release* ]]; then
	cp "$telegram_engine" "$telegram_assets/telegram-music/"
fi
"$script_dir/transcription/build.sh" "$transcription" "$archs"
"${vab_command[@]}" \
	--name "Volt" \
	--package-id im.volt.android \
	--activity-name VActivity \
	--version-code "$version_code" \
	--min-sdk-version 24 \
	--icon "$script_dir/../icon.png" \
	--cflag "-include \"$app_dir/vgc_android.h\"" \
	--package-overrides "$java_overrides" \
	--assets "$transcription/assets" \
	--libs "$transcription/libs" \
	--assets "$video_assets" \
	--assets "$emote_assets" \
	--assets "$telegram_assets" \
	--archs "$archs" \
	"${v_flags[@]}" \
	${extra[@]+"${extra[@]}"} \
	-o "$staged_apk" \
	"$app_dir"

# Release links hide every symbol libvolt.map does not export.
"$script_dir/check-jni.sh" "$staged_apk" "$java_overrides"
if [[ "$mode" == release* ]]; then
	check_release_apk_size "$staged_apk" "$variant"
	mv -f "$telegram_engine" "$out_dir/telegram-music.js"
fi
mv -f "$staged_apk" "$output"
echo "Built $output"

if [ "$mode" = run ]; then
	adb="$(command -v adb || echo "$ANDROID_SDK_ROOT/platform-tools/adb")"
	"$adb" install -r "$output"
	"$adb" shell am start -n im.volt.android/.VActivity
fi
