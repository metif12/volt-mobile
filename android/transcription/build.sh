#!/usr/bin/env bash
# Copyright (c) 2026 Alexander Medvednikov.
# Use of this source code is governed by the GNU General Public License
# version 3, which can be found in the LICENSE file.

# Build the Android transcription library and stage its license notices.
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
output="${1:?Missing package input directory}"
IFS=, read -ra archs <<< "${2:?Missing Android ABIs}"
transcription_archs=()
for abi in "${archs[@]}"; do
	# VoiceModelDownload only offers transcription in 64-bit processes.
	case "$abi" in
		arm64-v8a | x86_64) transcription_archs+=("$abi") ;;
	esac
done
mkdir -p "$output/assets" "$output/libs"
if (( ${#transcription_archs[@]} == 0 )); then exit 0; fi

cache="${VOLT_TRANSCRIPTION_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/volt-transcription}"
version=1.8.2
archive="$cache/whisper.cpp-$version.tar.gz"
model_license="$cache/whisper-model-LICENSE.txt"

fetch() (
	local file="$1" digest="$2" url="$3" download
	if [[ -f "$file" ]] && printf '%s  %s\n' "$digest" "$file" | shasum -a 256 -c --status; then
		return
	fi
	download=$(mktemp "$file.XXXXXX")
	trap 'rm -f "$download"' EXIT
	curl --proto '=https' --retry 2 --connect-timeout 15 --max-time 180 -fsSL "$url" -o "$download"
	printf '%s  %s\n' "$digest" "$download" | shasum -a 256 -c
	mv -f "$download" "$file"
)

mkdir -p "$cache" "$output/assets/transcription"
fetch "$archive" bcee25589bb8052d9e155369f6759a05729a2022d2a8085c1aa4345108523077 \
	"https://codeload.github.com/ggml-org/whisper.cpp/tar.gz/refs/tags/v$version"
fetch "$model_license" b5d65a59060e68c4ff940e1eddfa6f94b2d68fdf58ed7f4dd57721c997e35e9d \
	"https://raw.githubusercontent.com/openai/whisper/v20250625/LICENSE"
tar -xzf "$archive" -C "$output"
source_dir="$output/whisper.cpp-$version"
cp "$source_dir/LICENSE" "$output/assets/transcription/whisper.cpp-LICENSE.txt"
cp "$model_license" "$output/assets/transcription/whisper-model-LICENSE.txt"
cp "$script_dir/NOTICE.txt" "$output/assets/transcription/NOTICE.txt"

for abi in "${transcription_archs[@]}"; do
	build_dir="$output/$abi"
	cmake -S "$script_dir" -B "$build_dir" \
		-DCMAKE_TOOLCHAIN_FILE="$ANDROID_NDK_ROOT/build/cmake/android.toolchain.cmake" \
		-DANDROID_ABI="$abi" -DANDROID_PLATFORM=24 -DANDROID_STL=c++_static \
		-DCMAKE_BUILD_TYPE=Release -DWHISPER_SOURCE="$source_dir"
	cmake --build "$build_dir" --target volt_transcription --parallel 4
	mkdir -p "$output/libs/$abi"
	cp "$build_dir/libvolt_transcription.so" "$output/libs/$abi/"
done
