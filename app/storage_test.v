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

fn test_directory_size_sums_nested_files() ! {
	dir := os.join_path(os.vtmp_dir(), 'volt-storage-test')
	os.rmdir_all(dir) or {}
	os.mkdir_all(os.join_path(dir, 'nested'))!
	os.write_file(os.join_path(dir, 'a.bin'), '12345')!
	os.write_file(os.join_path(dir, 'nested', 'b.bin'), '123')!
	assert directory_size(dir) == 8
	assert directory_size(os.join_path(dir, 'missing')) == 0
	os.rmdir_all(dir) or {}
}

fn test_storage_category_names_round_trip() {
	for category in storage_categories {
		assert storage_category_from_name(category.str()) == category
	}
}
