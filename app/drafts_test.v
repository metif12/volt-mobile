module main

import os

fn test_chat_drafts_roundtrip_per_account() {
	dir := os.join_path(os.temp_dir(), 'volt-drafts-test-${os.getpid()}')
	defer {
		os.rmdir_all(dir) or {}
	}
	assert load_chat_drafts(dir, 5).len == 0
	save_chat_drafts(dir, 5, {
		12: 'hello\nthere'
		40: 'привет "мир"'
	})!
	drafts := load_chat_drafts(dir, 5)
	assert drafts[12] == 'hello\nthere'
	assert drafts[40] == 'привет "мир"'
	// Another account on the device never sees them.
	assert load_chat_drafts(dir, 6).len == 0
	assert load_chat_drafts(dir, 0).len == 0
	// The last draft removed leaves no file behind.
	save_chat_drafts(dir, 5, map[int]string{})!
	assert !os.exists(os.join_path(dir, chat_drafts_file))
}

fn test_corrupt_chat_drafts_are_ignored() {
	dir := os.join_path(os.temp_dir(), 'volt-drafts-corrupt-${os.getpid()}')
	defer {
		os.rmdir_all(dir) or {}
	}
	os.mkdir_all(dir)!
	os.write_file(os.join_path(dir, chat_drafts_file), '{not json')!
	assert load_chat_drafts(dir, 5).len == 0
}
