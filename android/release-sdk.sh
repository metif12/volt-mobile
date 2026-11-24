#!/usr/bin/env bash
# Stage SDK tools for vab without modifying the installed SDK.
set -euo pipefail

sdk=$(cd -- "${1:?Missing Android SDK directory}" && pwd -P)
staging="${2:?Missing staging directory}"
mkdir -p "$staging/build-tools"
for entry in "$sdk"/*; do
	[ "${entry##*/}" = build-tools ] || ln -s "$entry" "$staging/"
done

for tools in "$sdk"/build-tools/*; do
	[ -d "$tools" ] || continue
	staged_tools="$staging/build-tools/${tools##*/}"
	mkdir "$staged_tools"
	for tool in "$tools"/*; do
		[ "${tool##*/}" = aapt ] || ln -s "$tool" "$staged_tools/"
	done
	[ -x "$tools/aapt" ] || continue
	ln -s "$tools/aapt" "$staged_tools/aapt-original"
	cat > "$staged_tools/aapt" <<'EOF'
#!/usr/bin/env bash
# vab 0.4.x adds each native library separately before zipalign and signing.
# Omit its legacy armeabi entry only when it is a copy of the ARMv7 library.
if [[ $# = 4 && $1 = add && $2 = -v && $4 = lib/armeabi/libvolt.so ]] &&
	cmp -s "$4" lib/armeabi-v7a/libvolt.so; then
	exit 0
fi
exec "$(dirname -- "$0")/aapt-original" "$@"
EOF
	chmod +x "$staged_tools/aapt"
done
