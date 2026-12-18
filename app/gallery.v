// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os

// Saving downloaded attachments to the device's photo gallery.

struct GalleryMedia {
	path  string
	video bool
}

// local_message_media is the downloaded copy of an image or video message.
fn local_message_media(m MsgItem) ?GalleryMedia {
	if m.is_deleted || m.file.id <= 0 {
		return none
	}
	if m.file.shows_inline() {
		if path := find_local_image(images_dir(), m.chat_id, m.file.id) {
			return GalleryMedia{
				path: path
			}
		}
		return none
	}
	if m.file.is_video_message() {
		path := os.join_path(videos_dir(app().user_id), local_image_name(m.chat_id,
			m.file.id, video_mime))
		if os.is_file(path) {
			return GalleryMedia{
				path:  path
				video: true
			}
		}
	}
	return none
}

fn save_message_to_gallery(mut a App, id int) {
	i := message_index(a.msgs, id)
	if i == a.msgs.len || a.msgs[i].id != id {
		return
	}
	media := local_message_media(a.msgs[i]) or {
		a.status = tr('The file is not downloaded yet')
		return
	}
	a.status = gallery_status(platform_save_to_gallery(media.path, media.video))
}

// gallery_status turns the platform result into the status line:
// 0 saved, 1 permission missing, 2 failed, 3 pending.
fn gallery_status(result int) string {
	return match result {
		0 { tr('Saved to gallery') }
		1 { tr('Allow access to save to the gallery') }
		2 { tr('Could not save to gallery') }
		else { tr('Saving to gallery…') }
	}
}

// gallery_saved is the iOS completion callback.
fn gallery_saved(result int) {
	mut a := app()
	a.status = gallery_status(result)
	volt_refresh()
}
