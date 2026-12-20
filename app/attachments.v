// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math
import os
import ui

// The paperclip sheet above the composer, like Telegram's attachment menu.

const attachment_sheet_h = 104.0
const attachment_cell = 88.0
const attachment_tile = 52.0
const max_document_bytes = 32 * 1024 * 1024

struct AttachmentTile {
	id    string
	label string
	glyph string
}

// attachment_tiles lists what the open chat can attach.
fn attachment_tiles(has_gallery bool, has_camera bool, has_music bool, has_paste bool) []AttachmentTile {
	mut tiles := []AttachmentTile{}
	if has_gallery {
		tiles << AttachmentTile{
			id:    'attach_gallery'
			label: tr('Gallery')
			glyph: '▣'
		}
	}
	if has_camera {
		tiles << AttachmentTile{
			id:    'attach_camera'
			label: tr('Camera')
			glyph: '📷'
		}
		tiles << AttachmentTile{
			id:    'attach_video'
			label: tr('Video')
			glyph: '📹'
		}
	}
	tiles << AttachmentTile{
		id:    'attach_file'
		label: tr('File')
		glyph: '🗎'
	}
	if has_music {
		tiles << AttachmentTile{
			id:    'attach_music'
			label: tr('Music')
			glyph: '♫'
		}
	}
	if has_paste {
		tiles << AttachmentTile{
			id:    'attach_paste'
			label: tr('Paste')
			glyph: '▤'
		}
	}
	return tiles
}

fn toggle_attachment_menu(mut a App) {
	open := !a.attachment_menu && a.screen == .chat && a.chat.id > 0
	a.attachment_menu = open
	if open {
		a.sticker_picker = false
		volt_dismiss_keyboard()
	}
}

fn attachment_action(mut a App, id string) {
	a.attachment_menu = false
	match id {
		'attach_gallery' { pick_photo(mut a) }
		'attach_camera' { start_camera(mut a, false) }
		'attach_video' { start_camera(mut a, true) }
		'attach_file' { pick_file(mut a) }
		'attach_music' { open_music_library(mut a) }
		'attach_paste' { paste_image(mut a) }
		else {}
	}
}

fn attachment_sheet(tiles []AttachmentTile, frame ui.Rect) ui.Element {
	columns := math.max(1, int(frame.width / attachment_cell))
	cell_w := frame.width / columns
	mut cells := []ui.Element{}
	for i, tile in tiles {
		x := f64(i % columns) * cell_w
		y := f64(i / columns) * attachment_cell
		icon := ui.Element{
			...ui.view('', ui.rect((cell_w - attachment_tile) / 2, 6, attachment_tile,
				attachment_tile), box(theme().input, attachment_tile / 2), [
				label(tile.glyph, ui.rect(0, attachment_tile / 2 - 13, attachment_tile, 26),
					centered(theme().text, 22, false)),
			])
		}
		text := label(tile.label, ui.rect(0, attachment_tile + 10, cell_w, 18), centered(theme().dim,
			12, false))
		cells << ui.Element{
			...ui.button_view(tile.id, ui.rect(x, y, cell_w, attachment_cell),
				ui.BoxStyle{ transparent: true, radius: 10 }, [icon, text])
			accessibility_label: tile.label
		}
	}
	return ui.view('attachment_sheet', frame, field_box(), cells)
}

// pick_file opens the system document picker. The result arrives through the
// photo channel with its document flag set.
fn pick_file(mut a App) {
	if a.screen != .chat || a.chat.id == 0 || a.photo_pick.request != 0
		|| a.pending_image.bytes.len > 0 {
		return
	}
	volt_dismiss_keyboard()
	request := platform_pick_file()
	if request == 0 {
		a.status = 'Could not open the file picker'
		return
	}
	a.status = ''
	a.photo_pick = PhotoPick{
		request:     request
		chat_id:     a.chat.id
		session_gen: a.session_gen
		document:    true
	}
}

// finish_document_pick queues a picked document for sending. It reports
// whether it took ownership of the bytes.
fn finish_document_pick(mut a App, photo PhotoResult) bool {
	if photo.bytes.len == 0 {
		return false
	}
	if photo.bytes.len > max_document_bytes {
		a.status = 'The file is too large (the limit is 32 MB)'
		return false
	}
	name := if photo.name != '' { photo.name } else { 'file' }
	a.pending_image = PendingImage{
		bytes:    photo.bytes
		manifest: FileManifest{
			name:      name
			size:      photo.bytes.len
			mime:      document_mime(name)
			ephemeral: a.chat.private
		}
	}
	send_image(mut a, false)
	return true
}

// document_mime guesses a document's type from its name.
fn document_mime(name string) string {
	return match os.file_ext(name).to_lower() {
		'.pdf' { 'application/pdf' }
		'.zip' { 'application/zip' }
		'.txt' { 'text/plain' }
		'.json' { 'application/json' }
		'.csv' { 'text/csv' }
		'.md' { 'text/markdown' }
		'.mp3' { 'audio/mpeg' }
		'.wav' { 'audio/wav' }
		'.ogg' { 'audio/ogg' }
		'.mp4' { 'video/mp4' }
		'.mov' { 'video/quicktime' }
		'.png' { 'image/png' }
		'.jpg', '.jpeg' { 'image/jpeg' }
		'.gif' { 'image/gif' }
		'.webp' { 'image/webp' }
		'.apk' { 'application/vnd.android.package-archive' }
		else { 'application/octet-stream' }
	}
}
