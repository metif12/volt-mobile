// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math
import os
import ui

// Storage management: the local media caches, their sizes, and clearing them,
// opened from Settings.

enum StorageCategory {
	images
	videos
	voice
	stickers
	avatars
}

struct StorageState {
mut:
	open       bool
	measured   bool
	measuring  bool
	clearing   bool
	sizes      map[StorageCategory]i64
	total      i64
	confirm    StorageCategory
	confirm_at i64
}

const storage_confirm_ms = 5000
const storage_categories = [StorageCategory.images, StorageCategory.videos, StorageCategory.voice,
	StorageCategory.stickers, StorageCategory.avatars]

fn storage_category_dir(category StorageCategory) string {
	return match category {
		.images { images_dir() }
		.videos { os.join_path(platform_data_dir(), 'videos') }
		.voice { os.join_path(platform_data_dir(), 'voice') }
		.stickers { stickers_dir() }
		.avatars { avatars_dir() }
	}
}

fn storage_category_label(category StorageCategory) string {
	return match category {
		.images { tr('Photos') }
		.videos { tr('Videos') }
		.voice { tr('Voice messages') }
		.stickers { tr('Stickers') }
		.avatars { tr('Avatars') }
	}
}

fn storage_category_from_name(name string) StorageCategory {
	return match name {
		'videos' { .videos }
		'voice' { .voice }
		'stickers' { .stickers }
		'avatars' { .avatars }
		else { .images }
	}
}

fn directory_size(path string) i64 {
	if !os.is_dir(path) {
		return 0
	}
	mut total := i64(0)
	for entry in os.ls(path) or { return total } {
		full := os.join_path(path, entry)
		if os.is_dir(full) {
			total += directory_size(full)
		} else if os.is_file(full) {
			total += os.file_size(full)
		}
	}
	return total
}

fn format_bytes(bytes i64) string {
	if bytes < 1024 {
		return '${bytes} B'
	}
	units := ['KB', 'MB', 'GB', 'TB']
	mut value := f64(bytes) / 1024
	mut unit := 0
	for value >= 1024 && unit < units.len - 1 {
		value /= 1024
		unit++
	}
	return if value < 10 {
		'${value:.1f} ${units[unit]}'
	} else {
		'${int(math.round(value))} ${units[unit]}'
	}
}

fn open_storage(mut a App) {
	a.storage = StorageState{
		open: true
	}
	measure_storage(mut a)
}

fn close_storage(mut a App) {
	a.storage = StorageState{}
}

fn measure_storage(mut a App) {
	if a.storage.measuring {
		return
	}
	a.storage.measuring = true
	gen := a.session_gen
	spawn fn [gen] () {
		mut sizes := map[StorageCategory]i64{}
		mut total := i64(0)
		for category in storage_categories {
			size := directory_size(storage_category_dir(category))
			sizes[category] = size
			total += size
		}
		post(gen, fn [sizes, total] (mut a App) {
			if !a.storage.open {
				return
			}
			a.storage.sizes = sizes
			a.storage.total = total
			a.storage.measured = true
			a.storage.measuring = false
		})
	}()
}

fn (s &StorageState) confirming(category StorageCategory) bool {
	return s.confirm == category && s.confirm_at > 0 && now_ms() - s.confirm_at < storage_confirm_ms
}

fn storage_action(mut a App, id string) {
	if id in ['storage_close', 'back'] {
		close_storage(mut a)
		return
	}
	if !id.starts_with('storage_clear:') {
		return
	}
	category := storage_category_from_name(id.all_after(':'))
	if a.storage.confirming(category) {
		clear_storage_category(mut a, category)
		return
	}
	a.storage.confirm = category
	a.storage.confirm_at = now_ms()
}

fn clear_storage_category(mut a App, category StorageCategory) {
	if a.storage.clearing {
		return
	}
	a.storage.clearing = true
	// Drop the in-memory copies so the app downloads what it still needs.
	match category {
		.images { a.images.clear() }
		.avatars { a.avatars.clear() }
		else {}
	}
	gen := a.session_gen
	dir := storage_category_dir(category)
	spawn fn [gen, dir] () {
		os.rmdir_all(dir) or {}
		post(gen, fn (mut a App) {
			if !a.storage.open {
				return
			}
			a.storage.clearing = false
			a.storage.measured = false
			a.storage.confirm_at = 0
			measure_storage(mut a)
		})
	}()
}

fn storage_view(mut a App, b ui.Rect, top f64) ui.Element {
	if !a.storage.measured && !a.storage.measuring {
		measure_storage(mut a)
	}
	width := b.width - 2 * pad
	mut children := []ui.Element{}
	children << label(if a.storage.measured {
		format_bytes(a.storage.total)
	} else {
		tr('Calculating…')
	}, ui.rect(pad, top + header_h + 16, width, 40), style(c_text, 32, true))
	children << label(tr('Cached media on this device'), ui.rect(pad, top + header_h + 58, width,
		20), style(c_dim, 13, false))
	mut y := top + header_h + 92
	for category in storage_categories {
		size := a.storage.sizes[category]
		confirm := a.storage.confirming(category)
		children << ui.view('', ui.rect(pad, y, width, 60), bordered_box(c_panel, 10, c_line), [
			label(storage_category_label(category), ui.rect(14, 9, width - 130, 20), style(c_text,
				15, false)),
			label(if a.storage.measured {
				format_bytes(size)
			} else {
				tr('Calculating…')
			}, ui.rect(14, 31, width - 130, 18), style(c_dim, 12, false)),
			ui.Element{
				...ui.button('storage_clear:${category.str()}', if confirm {
					tr('Confirm')
				} else {
					tr('Clear')
				}, ui.rect(width - 110, 10, 96, 40), box(if confirm { c_danger } else { c_input },
					8), centered(if confirm { 0xffffff } else { c_text }, 13, false))
				enabled: size > 0 && !a.storage.clearing
			},
		])
		y += 68
	}
	children << label(tr('Photos, videos, voice messages and stickers are cached copies. Clearing a category frees the space; media that is still on the server downloads again when you open it.'),
		ui.rect(pad, y + 8, width, 56), ui.TextStyle{
			color: c_dim
			size:  12
			lines: 3
		})
	mut elements := [page_header(b.width, top, tr('Storage'), '', true, false, false, false,
		false)]
	elements << children
	return ui.view('storage', b, box(c_bg, 0), elements)
}
