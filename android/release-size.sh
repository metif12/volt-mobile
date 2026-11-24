# Shared byte limits for local release builds and published APKs.
check_release_apk_size() {
	local apk="$1" variant="$2" size limit
	case "$variant" in
		arm) limit=2500000 ;;
		universal) limit=5000000 ;;
		*) printf 'Unknown APK variant: %s\n' "$variant" >&2; return 1 ;;
	esac
	size=$(wc -c < "$apk") || return
	if (( size > limit )); then
		printf 'The %s APK is %d bytes and exceeds the %d-byte limit\n' "$variant" "$((size))" "$limit" >&2
		return 1
	fi
}
