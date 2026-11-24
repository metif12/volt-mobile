# Shared byte limit for local release builds and published APKs.
check_release_apk_size() {
	local apk="$1" size limit=5000000
	size=$(wc -c < "$apk") || return
	if (( size > limit )); then
		printf 'Release APK is %d bytes and exceeds the 5 MB limit (%d bytes)\n' "$((size))" "$limit" >&2
		return 1
	fi
}
