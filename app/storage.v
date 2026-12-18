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
	open        bool
	measured    bool
	measuring   bool
	clearing    bool
	measure_gen int
	sizes       map[StorageCategory]StorageSize
	total       i64
	confirm     StorageCategory
	confirm_at  i64
}

// StorageSize is a category's size on disk and how much of it clearing
// removes. The rest exists only on this device.
struct StorageSize {
	total     i64
	clearable i64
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

// storage_file_clearable reports whether a cached file can be deleted because
// it can be fetched again. Ephemeral images and videos from private chats are
// erased from the server once every participant acknowledged them; a `.seen`
// marker records that this device did, so its copy may be the only one left.
// It also answers other devices' recovery requests. Voice messages in private
// chats other than Saved Messages are erased the same way, so only those from
// chats known to keep them on the server (`refetchable_chats`) are cleared.
fn storage_file_clearable(category StorageCategory, dir string, name string, refetchable_chats map[int]bool) bool {
	return match category {
		.images, .videos {
			!name.ends_with('.seen')
				&& !os.is_file(os.join_path(dir, name.all_before_last('.') + '.seen'))
		}
		.voice {
			chat_id := name.all_before('_').int()
			name.ends_with('.wav') && chat_id > 0 && refetchable_chats[chat_id]
		}
		.stickers, .avatars {
			true
		}
	}
}

// scan_storage measures a category's directory and, when clear is set,
// deletes the files storage_file_clearable allows.
fn scan_storage(category StorageCategory, path string, refetchable_chats map[int]bool, clear bool) StorageSize {
	if !os.is_dir(path) {
		return StorageSize{}
	}
	mut total := i64(0)
	mut clearable := i64(0)
	for entry in os.ls(path) or { return StorageSize{} } {
		full := os.join_path(path, entry)
		if os.is_dir(full) {
			sub := scan_storage(category, full, refetchable_chats, clear)
			total += sub.total
			clearable += sub.clearable
		} else if os.is_file(full) {
			size := os.file_size(full)
			if storage_file_clearable(category, path, entry, refetchable_chats) {
				if clear {
					os.rm(full) or {
						total += size
						continue
					}
					continue
				}
				clearable += size
			}
			total += size
		}
	}
	return StorageSize{
		total:     total
		clearable: clearable
	}
}

// storage_refetchable_chats lists the chats whose voice messages stay on the
// server: community channels, non-private chats and Saved Messages.
fn storage_refetchable_chats(a &App) map[int]bool {
	mut chats := map[int]bool{}
	for chat in a.channels {
		if !chat.private || chat.is_saved {
			chats[chat.id] = true
		}
	}
	for chat in a.dms {
		if !chat.private || chat.is_saved {
			chats[chat.id] = true
		}
	}
	return chats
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
		open:        true
		measure_gen: a.storage.measure_gen
	}
	measure_storage(mut a)
}

fn close_storage(mut a App) {
	a.storage = StorageState{
		measure_gen: a.storage.measure_gen
	}
}

// measure_storage starts a new measurement. Only the newest one applies its
// result, so a measurement started before a later clear cannot leave stale
// sizes behind.
fn measure_storage(mut a App) {
	a.storage.measuring = true
	a.storage.measure_gen++
	measure := a.storage.measure_gen
	gen := a.session_gen
	chats := storage_refetchable_chats(a)
	spawn fn [gen, measure, chats] () {
		mut sizes := map[StorageCategory]StorageSize{}
		mut total := i64(0)
		for category in storage_categories {
			size := scan_storage(category, storage_category_dir(category), chats, false)
			sizes[category] = size
			total += size.total
		}
		post(gen, fn [measure, sizes, total] (mut a App) {
			if !a.storage.open || a.storage.measure_gen != measure {
				return
			}
			a.storage.sizes = sizes
			a.storage.total = total
			a.storage.measured = true
			a.storage.measuring = false
		})
	}()
}

fn (s &StorageState) confirming(category StorageCategory, now i64) bool {
	return s.confirm == category && s.confirm_at > 0 && now - s.confirm_at < storage_confirm_ms
}

// storage_tap arms a category's Clear button, or reports that the tap
// confirms the armed one.
fn (mut s StorageState) storage_tap(category StorageCategory, now i64) bool {
	if s.confirming(category, now) {
		s.confirm_at = 0
		return true
	}
	s.confirm = category
	s.confirm_at = now
	return false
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
	if a.storage.storage_tap(category, now_ms()) {
		clear_storage_category(mut a, category)
	}
}

fn clear_storage_category(mut a App, category StorageCategory) {
	if a.storage.clearing {
		return
	}
	a.storage.clearing = true
	// Drop the in-memory copies so the app reloads or downloads what it needs.
	match category {
		.images, .videos { a.images.clear() }
		.stickers { a.stickers.images.clear() }
		.avatars { a.avatars.clear() }
		.voice {}
	}
	gen := a.session_gen
	dir := storage_category_dir(category)
	chats := storage_refetchable_chats(a)
	spawn fn [gen, category, dir, chats] () {
		scan_storage(category, dir, chats, true)
		post(gen, fn (mut a App) {
			if !a.storage.open {
				return
			}
			a.storage.clearing = false
			a.storage.measured = false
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
	}, ui.rect(pad, top + header_h + 16, width, 40), style(theme().text, 32, true))
	children << label(tr('Cached media on this device'), ui.rect(pad, top + header_h + 58, width,
		20), style(theme().dim, 13, false))
	mut y := top + header_h + 92
	for category in storage_categories {
		size := a.storage.sizes[category]
		confirm := a.storage.confirming(category, now_ms())
		kept := size.total - size.clearable
		size_text := if !a.storage.measured {
			tr('Calculating…')
		} else if kept > 0 {
			format_bytes(size.total) + ' · ' +
				tr('{size} only on this device').replace('{size}', format_bytes(kept))
		} else {
			format_bytes(size.total)
		}
		children << ui.view('', ui.rect(pad, y, width, 60), bordered_box(theme().panel, 10, theme().line), [
			label(storage_category_label(category), ui.rect(14, 9, width - 130, 20), style(theme().text,
				15, false)),
			label(size_text, ui.rect(14, 31, width - 130, 18), style(theme().dim, 12, false)),
			ui.Element{
				...ui.button('storage_clear:${category.str()}', if confirm {
					tr('Confirm')
				} else {
					tr('Clear')
				}, ui.rect(width - 110, 10, 96, 40), box(if confirm {
					theme().danger
				} else {
					theme().input
				},
					8), centered(if confirm { 0xffffff } else { theme().text }, 13, false))
				enabled: size.clearable > 0 && !a.storage.clearing
			},
		])
		y += 68
	}
	children << label(tr('Clearing removes copies that download again when you open them. Photos, videos and voice messages from private chats stay: the server erased them, so this device may have the only copy.'),
		ui.rect(pad, y + 8, width, 56), ui.TextStyle{
			color: theme().dim
			size:  12
			lines: 3
		})
	mut elements := [page_header(b.width, top, tr('Storage'), '', true, false, false, false,
		false)]
	elements << children
	return ui.view('storage', b, box(theme().bg, 0), elements)
}
