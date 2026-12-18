// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os

fn test_format_bytes() {
	assert format_bytes(0) == '0 B'
	assert format_bytes(1023) == '1023 B'
	assert format_bytes(1024) == '1.0 KB'
	assert format_bytes(1536) == '1.5 KB'
	assert format_bytes(10 * 1024 * 1024) == '10 MB'
	assert format_bytes(3 * 1024 * 1024 * 1024) == '3.0 GB'
}

fn test_scan_storage_sums_nested_files() ! {
	dir := os.join_path(os.vtmp_dir(), 'volt-storage-test')
	os.rmdir_all(dir) or {}
	os.mkdir_all(os.join_path(dir, 'nested'))!
	os.write_file(os.join_path(dir, 'a.bin'), '12345')!
	os.write_file(os.join_path(dir, 'nested', 'b.bin'), '123')!
	assert scan_storage(.stickers, dir, map[int]bool{}, false) == StorageSize{
		total:     8
		clearable: 8
	}
	assert scan_storage(.stickers, os.join_path(dir, 'missing'), map[int]bool{}, false).total == 0
	os.rmdir_all(dir) or {}
}

fn test_storage_category_names_round_trip() {
	for category in storage_categories {
		assert storage_category_from_name(category.str()) == category
	}
}

fn test_storage_clear_keeps_device_only_media() ! {
	dir := os.join_path(os.vtmp_dir(), 'volt-storage-clear-test')
	os.rmdir_all(dir) or {}
	images := os.join_path(dir, 'images')
	videos := os.join_path(dir, 'videos', '7')
	voice := os.join_path(dir, 'voice', '7')
	os.mkdir_all(images)!
	os.mkdir_all(videos)!
	os.mkdir_all(voice)!
	// An acknowledged ephemeral image and video stay with their markers.
	os.write_file(os.join_path(images, '5_10.png'), '12345')!
	os.write_file(os.join_path(images, '5_10.seen'), '')!
	os.write_file(os.join_path(images, '9_11.jpg'), '123')!
	os.write_file(os.join_path(videos, '5_12.mp4'), '1234')!
	os.write_file(os.join_path(videos, '5_12.seen'), '')!
	os.write_file(os.join_path(videos, '9_13.mp4'), '12')!
	// Chat 9 keeps its files on the server; private chat 5 does not.
	os.write_file(os.join_path(voice, '5_14.wav'), '123456')!
	os.write_file(os.join_path(voice, '9_15.wav'), '1')!
	chats := {
		9: true
	}
	assert scan_storage(.images, images, chats, false) == StorageSize{
		total:     8
		clearable: 3
	}
	assert scan_storage(.voice, os.join_path(dir, 'voice'), chats, false) == StorageSize{
		total:     7
		clearable: 1
	}
	scan_storage(.images, images, chats, true)
	scan_storage(.videos, os.join_path(dir, 'videos'), chats, true)
	scan_storage(.voice, os.join_path(dir, 'voice'), chats, true)
	assert os.is_file(os.join_path(images, '5_10.png'))
	assert os.is_file(os.join_path(images, '5_10.seen'))
	assert !os.exists(os.join_path(images, '9_11.jpg'))
	assert os.is_file(os.join_path(videos, '5_12.mp4'))
	assert os.is_file(os.join_path(videos, '5_12.seen'))
	assert !os.exists(os.join_path(videos, '9_13.mp4'))
	assert os.is_file(os.join_path(voice, '5_14.wav'))
	assert !os.exists(os.join_path(voice, '9_15.wav'))
	assert scan_storage(.images, images, chats, false).clearable == 0
	os.rmdir_all(dir) or {}
}

fn test_storage_clear_needs_a_second_tap_in_time() {
	mut s := StorageState{}
	assert !s.storage_tap(.images, 1000)
	assert s.confirming(.images, 1000)
	assert !s.confirming(.videos, 1000)
	// A second tap within the window confirms and disarms.
	assert s.storage_tap(.images, 1000 + storage_confirm_ms - 1)
	assert !s.confirming(.images, 1000 + storage_confirm_ms - 1)
	// A tap after the window arms again instead of clearing.
	assert !s.storage_tap(.videos, 10000)
	assert !s.storage_tap(.videos, 10000 + storage_confirm_ms)
	assert s.confirming(.videos, 10000 + storage_confirm_ms)
	// Arming another category drops the first.
	assert !s.storage_tap(.voice, 20000)
	assert !s.storage_tap(.stickers, 20001)
	assert !s.confirming(.voice, 20001)
	assert !s.storage_tap(.voice, 20002)
	assert s.storage_tap(.voice, 20003)
}
