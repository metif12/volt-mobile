#!/usr/bin/env bash
# Builds the Volt Android APK from the shared ui2 app in mobile/app.
#
#   ./build.sh            debug APK (arm64-v8a + x86_64)  -> build/volt.apk
#   ./build.sh release    optimized APK, all ABIs           -> build/volt-release.apk
#   ./build.sh run        debug APK, installed and launched on a device
#
# VOLT_DEV=1 talks to http://localhost:8077 (use `adb reverse tcp:8077
# tcp:8077` and `adb reverse tcp:8087 tcp:8087` for a device). VOLT_ARCHS
# overrides the ABIs, e.g. VOLT_ARCHS=arm64-v8a.
#
# Needs V, vab (`v install vab && v ~/.vmodules/vab`), a JDK 17, and the
# Android SDK with an NDK, build-tools and a platform (Android Studio's SDK at
# ~/Library/Android/sdk is found automatically).
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
app_dir="$(cd -- "$script_dir/../app" && pwd)"
out_dir="$script_dir/build"
ui2_assets="${VMODULES:-$HOME/.vmodules}/ui2/assets"
mode="${1:-debug}"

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
	for candidate in "${ANDROID_HOME:-}" "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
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
if [ ! -f "$ui2_assets/fonts/NotoEmoji-Regular.ttf" ]; then
	echo "ui2's emoji font is missing from $ui2_assets/fonts" >&2
	exit 1
fi
v_flags=(-f '-enable-globals' -f '-d sokol_gles3')
case "${VOLT_DEV:-}" in
	1 | true | yes | on) v_flags+=(-f '-d volt_dev') ;;
esac

archs="${VOLT_ARCHS:-arm64-v8a,x86_64}"
output="$out_dir/volt.apk"
extra=()
case "$mode" in
	debug | run) ;;
	release)
		archs="${VOLT_ARCHS:-arm64-v8a,armeabi-v7a,x86_64}"
		output="$out_dir/volt-release.apk"
		extra+=(-prod)
		;;
	*)
		echo "usage: $0 [debug|release|run]" >&2
		exit 1
		;;
esac

mkdir -p "$out_dir"
"$vab" \
	--name "Volt" \
	--package-id im.volt.android \
	--activity-name VActivity \
	--version-code 3 \
	--min-sdk-version 24 \
	--icon "$script_dir/../icon.png" \
	--assets "$ui2_assets" \
	--package-overrides "$script_dir/java" \
	--archs "$archs" \
	"${v_flags[@]}" \
	${extra[@]+"${extra[@]}"} \
	-o "$output" \
	"$app_dir"

echo "Built $output"

if [ "$mode" = run ]; then
	adb="$(command -v adb || echo "$ANDROID_SDK_ROOT/platform-tools/adb")"
	"$adb" install -r "$output"
	"$adb" shell am start -n im.volt.android/.VActivity
fi
