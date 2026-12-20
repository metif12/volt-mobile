#!/usr/bin/env bash
# Copyright (c) 2026 Alexander Medvednikov.
# Use of this source code is governed by the GNU General Public License
# version 3, which can be found in the LICENSE file.

# Builds the Volt iOS app from the shared ui app in app/.
#
#   ./build.sh simulator        build/simulator/Volt.app
#   ./build.sh run              build, install and launch in the simulator
#   ./build.sh device           build/device/Volt.app, signed
#   ./build.sh run-device       build, install and launch on a USB iPhone
#   ./build.sh catalyst         build/catalyst/Volt.app: the UIKit app on this Mac
#   ./build.sh xcode            build/xcode/<platform>/libvolt.a for xcode/ (run by Xcode)
#
# VOLT_DEV=1 talks to http://localhost:8077 (not from a phone: there,
# localhost is the phone). Needs Xcode with the iOS SDKs; `catalyst` only
# needs the macOS SDK.
#
# Device builds sign with the first "Apple Development" identity, or
# SIGN_IDENTITY. The phone needs a development profile for BUNDLE_ID
# (default im.volt.iosclient): open xcode/VoltIOSClient.xcodeproj once, pick
# your team under Signing & Capabilities and run it, or set
# PROVISIONING_PROFILE to a .mobileprovision file.
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
app_src="$(cd -- "$script_dir/../app" && pwd)"
mode="${1:-simulator}"
bundle_id="${BUNDLE_ID:-im.volt.iosclient}"
min_version="${IPHONEOS_DEPLOYMENT_TARGET:-15.0}"
app_name="Volt"

# Xcode runs scripts with a minimal PATH.
vexe="${VEXE:-$(command -v v || true)}"
for candidate in "$HOME/code/v/v" "$HOME/v/v" /opt/homebrew/bin/v /usr/local/bin/v; do
	[ -n "$vexe" ] && break
	[ -x "$candidate" ] && vexe="$candidate"
done
if [ -z "$vexe" ]; then
	echo "V not found: put it on PATH or set VEXE" >&2
	exit 1
fi
vexeroot="$("$vexe" -e 'println(@VEXEROOT)')"

sdk_extra=()
case "$mode" in
	simulator | run)
		sdk=iphonesimulator
		target="${IOS_SIM_ARCH:-$(uname -m)}-apple-ios$min_version-simulator"
		build_dir="$script_dir/build/simulator"
		;;
	device | run-device)
		sdk=iphoneos
		target="arm64-apple-ios$min_version"
		build_dir="$script_dir/build/device"
		;;
	catalyst)
		sdk=macosx
		target="$(uname -m)-apple-ios$min_version-macabi"
		build_dir="$script_dir/build/catalyst"
		ios_support="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
		sdk_extra=(-iframework "$ios_support/System/Library/Frameworks" -isystem "$ios_support/usr/include")
		;;
	xcode)
		sdk="${PLATFORM_NAME:?run from Xcode, or use another mode}"
		arch="${CURRENT_ARCH:-${ARCHS%% *}}"
		[ "$arch" = undefined_arch ] && arch="${ARCHS%% *}"
		target="$arch-apple-ios$min_version"
		[ "$sdk" = iphonesimulator ] && target="$target-simulator"
		build_dir="$script_dir/build/xcode/$sdk"
		;;
	*)
		echo "usage: $0 [simulator|run|device|run-device|catalyst|xcode]" >&2
		exit 1
		;;
esac

v_flags=(-os ios -enable-globals)
case "${VOLT_DEV:-}" in
	1 | true | yes | on) v_flags+=(-d volt_dev) ;;
esac

sdk_root="$(xcrun --sdk "$sdk" --show-sdk-path)"
cc=(xcrun --sdk "$sdk" clang -target "$target" -isysroot "$sdk_root" ${sdk_extra[@]+"${sdk_extra[@]}"})
includes=(
	-I "$vexeroot/thirdparty/mbedtls/include"
	-I "$vexeroot/thirdparty/mbedtls/library"
	-I "$vexeroot/thirdparty/mbedtls/3rdparty/everest/include"
	-I "$vexeroot/thirdparty/mbedtls/3rdparty/everest/include/everest"
	-I "$vexeroot/thirdparty/mbedtls/3rdparty/everest/include/everest/kremlib"
	-I "$vexeroot/thirdparty/fontstash"
	-I "$vexeroot/thirdparty/stdatomic/nix"
)
obj_dir="$build_dir/obj"
mkdir -p "$obj_dir"

echo "[1/4] V -> C" >&2
# Backport TextStyle.font_family while this ui version's UIKit backend
# only uses the system font. Leave the shared ui checkout intact.
module_roots="$("$vexe" -e 'import os; print(os.vmodules_paths().join(":"))')"
IFS=: read -r -a module_paths <<< "$module_roots"
ui_src=
for module_path in "${module_paths[@]}"; do
	if [ -f "$module_path/ui/uikit/ui_ios.v" ]; then
		ui_src="$module_path/ui"
		break
	fi
done
: "${ui_src:?ui must be installed in a V modules directory}"
ui_overlay=$(mktemp -d "$build_dir/ui-modules.XXXXXX")
trap 'rm -rf "$ui_overlay"' EXIT
mkdir -p "$ui_overlay/ui"
cp "$ui_src/v.mod" "$ui_overlay/ui/"
ln -s "$ui_src/core" "$ui_overlay/ui/core"
cp -R "$ui_src/uikit" "$ui_overlay/ui/uikit"
patch -s -d "$ui_overlay/ui" -p1 < "$script_dir/ui-font-family.patch"
patch -s -d "$ui_overlay/ui" -p1 < "$script_dir/ui-circle.patch"
patch -s -d "$ui_overlay/ui" -p1 < "$script_dir/ui-pull-to-refresh.patch"
patch -s -d "$ui_overlay/ui" -p1 < "$script_dir/ui-swipe-right.patch"
VMODULES="$ui_overlay:$module_roots" "$vexe" "${v_flags[@]}" -o "$build_dir/main.c" "$app_src"

# The C files that V's iOS flags name as host-built objects, rebuilt for this
# SDK, and mbedtls for the message encryption (V's net module, which links it
# elsewhere, does not build for iOS).
echo "[2/4] C dependencies ($target)" >&2
deps=(
	"$vexeroot/thirdparty/ios/ios.m"
	"$vexeroot/vlib/builtin/segfault_handler_nix.c"
	"$vexeroot/vlib/sync/thread_helper.c"
	"$vexeroot/vlib/os/execute_capture_nix.c"
	"$vexeroot/vlib/fontstash/fontstash_impl.c"
	"$vexeroot"/thirdparty/mbedtls/library/*.c
)
objects=()
for src in "${deps[@]}"; do
	obj="$obj_dir/$(basename "${src%.*}").o"
	objects+=("$obj")
	if [ "$obj" -nt "$src" ] && [ "$obj" -nt "$0" ]; then
		continue
	fi
	lang=c
	[[ "$src" == *.m ]] && lang=objective-c
	"${cc[@]}" -x "$lang" -c -O2 -w "${includes[@]}" -I "$(dirname "$src")" "$src" -o "$obj"
done

echo "[3/4] App" >&2
# Manual reference counting: ui's UIKit backend and the transport expect it.
"${cc[@]}" -x objective-c -std=gnu11 -fno-objc-arc -w \
	-Wno-incompatible-function-pointer-types -Wno-int-conversion \
	"${includes[@]}" -c "$build_dir/main.c" -o "$obj_dir/main.o"

if [ "$mode" = xcode ]; then
	rm -f "$build_dir/libvolt.a"
	libtool -static -o "$build_dir/libvolt.a" "$obj_dir/main.o" "${objects[@]}"
	echo "Built $build_dir/libvolt.a" >&2
	exit 0
fi

bundle="$build_dir/$app_name.app"
rm -rf "$bundle"
if [ "$mode" = catalyst ]; then
	contents="$bundle/Contents"
	exe_dir="$contents/MacOS"
	res_dir="$contents/Resources"
	plist="$contents/Info.plist"
	mkdir -p "$exe_dir" "$res_dir"
else
	exe_dir="$bundle"
	res_dir="$bundle"
	plist="$bundle/Info.plist"
	mkdir -p "$bundle"
fi
"${cc[@]}" "$obj_dir/main.o" "${objects[@]}" \
	${sdk_extra[@]+-F "$ios_support/System/Library/Frameworks"} \
	-framework Foundation -framework QuartzCore -framework UIKit -framework AVFoundation -framework AVKit -framework Speech \
	-framework CoreGraphics -framework CoreMedia -framework Photos -framework PhotosUI -framework ImageIO -framework SafariServices -framework UniformTypeIdentifiers -framework WebKit -lobjc -lm \
	-o "$exe_dir/$app_name"

cp "$script_dir/Info.plist" "$plist"
cp -R "$script_dir/ru.lproj" "$script_dir/ja.lproj" "$res_dir/"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle_id" "$plist"
case "${VOLT_DEV:-}" in
	1 | true | yes | on)
		/usr/libexec/PlistBuddy -c "Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true" "$plist"
		;;
esac
if [ "$mode" != catalyst ]; then
	mkdir -p "$res_dir/Base.lproj"
	xcrun ibtool --compile "$res_dir/Base.lproj/LaunchScreen.storyboardc" \
		"$script_dir/LaunchScreen.storyboard" --target-device iphone --target-device ipad \
		--minimum-deployment-target "$min_version" >/dev/null
	xcrun actool "$script_dir/Assets.xcassets" --compile "$res_dir" --platform "$sdk" \
		--minimum-deployment-target "$min_version" --app-icon AppIcon \
		--output-partial-info-plist "$build_dir/assets-info.plist" >/dev/null
	/usr/libexec/PlistBuddy -c "Merge $build_dir/assets-info.plist" "$plist" >/dev/null
fi

echo "[4/4] Sign" >&2
if [ "$sdk" != iphoneos ]; then
	codesign --force --sign - "$bundle"
else
	identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development[^"]*\)".*/\1/p' | head -1)}"
	if [ -z "$identity" ]; then
		echo "No Apple Development signing identity. Add your Apple ID in Xcode > Settings > Accounts, or set SIGN_IDENTITY." >&2
		exit 1
	fi
	cat >"$build_dir/entitlements.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>get-task-allow</key>
	<true/>
</dict>
</plist>
PLIST
	if [ -n "${PROVISIONING_PROFILE:-}" ]; then
		cp "$PROVISIONING_PROFILE" "$bundle/embedded.mobileprovision"
	fi
	codesign --force --sign "$identity" --entitlements "$build_dir/entitlements.plist" "$bundle"
fi
echo "Built $bundle" >&2

case "$mode" in
	run)
		device="${IOS_SIM_DEVICE_ID:-$(xcrun simctl list devices available | awk -F '[()]' '/Booted/ { print $2; exit }')}"
		if [ -z "$device" ]; then
			device="$(xcrun simctl list devices available | awk -F '[()]' '/iPhone/ { print $2; exit }')"
			xcrun simctl boot "$device"
		fi
		open -a Simulator >/dev/null 2>&1 || true
		xcrun simctl install "$device" "$bundle"
		xcrun simctl launch --terminate-running-process "$device" "$bundle_id"
		;;
	run-device)
		device="${IOS_DEVICE_ID:-$(xcrun devicectl list devices 2>/dev/null | grep -Eo '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' | head -1)}"
		if [ -z "$device" ]; then
			echo "No iPhone found: connect, unlock and trust this Mac (xcrun devicectl list devices)." >&2
			exit 1
		fi
		xcrun devicectl device install app --device "$device" "$bundle"
		xcrun devicectl device process launch --device "$device" "$bundle_id"
		;;
esac
