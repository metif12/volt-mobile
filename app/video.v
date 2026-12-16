// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os
import ui

fn video_attachment_button(mut a App, msg MsgItem, frame ui.Rect) ui.Element {
	if msg.file.blurred && !a.revealed_images[msg.file.id] {
		return ui.button('image_reveal:${msg.file.id}', tr('Reveal video'), frame, box(theme().panel, 8),
			centered(theme().accent, 13, true))
	}
	mut caption := tr('Download video')
	mut enabled := true
	if st := a.images[image_key(msg.chat_id, msg.file.id)] {
		match st.status {
			.ready {
				if msg.file.ephemeral && !st.acked {
					ack_local_media(mut a, msg.chat_id, msg.file.id, videos_dir(a.user_id))
				}
				caption = tr('Play video')
			}
			.loading {
				caption = tr('Downloading video…')
				enabled = false
			}
			.removed {
				caption = tr('Video no longer available')
				enabled = false
			}
			.failed {
				caption = tr('Retry video download')
			}
		}
	}
	if enabled {
		return ui.button('video:${msg.id}', caption, frame, box(theme().panel, 8),
			centered(theme().accent, 13, true))
	}
	return label(caption, frame, centered(theme().dim, 13, false))
}

fn open_video_attachment(mut a App, message_id int) {
	items := if a.media.open { a.media.items } else { a.msgs }
	for msg in items {
		if msg.id != message_id || !msg.file.is_video_message() || msg.chat_id != a.chat.id {
			continue
		}
		if msg.file.blurred && !a.revealed_images[msg.file.id] {
			return
		}
		key := image_key(msg.chat_id, msg.file.id)
		if st := a.images[key] {
			if st.status == .ready {
				if os.is_file(st.path) {
					stop_music(mut a)
					platform_play_video(st.path)
					return
				}
				a.images.delete(key)
			} else if st.status == .failed {
				retry_image(mut a, msg.chat_id, msg.file.id)
			}
		} else {
			// A sender (or an earlier launch) may already have this video.
			path := os.join_path(videos_dir(a.user_id), local_image_name(msg.chat_id, msg.file.id,
				video_mime))
			if os.is_file(path) {
				stop_music(mut a)
				platform_play_video(path)
			}
		}
		image_state(mut a, msg.chat_id, msg.file)
		return
	}
}
