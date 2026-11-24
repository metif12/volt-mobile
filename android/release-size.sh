# Shared byte limits for local release builds and published APKs.
check_release_apk_size() {
	local apk="$1" variant="$2" size limit_mb limit
	case "$variant" in
		arm) limit_mb=3 ;;
		universal) limit_mb=5 ;;
		*) printf 'Unknown APK variant: %s\n' "$variant" >&2; return 1 ;;
	esac
	limit=$((limit_mb * 1000000))
	size=$(wc -c < "$apk") || return
	if (( size > limit )); then
		printf 'The %s APK is %d bytes and exceeds the %d MB limit (%d bytes)\n' "$variant" "$((size))" "$limit_mb" "$limit" >&2
		return 1
	fi
}
