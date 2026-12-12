// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import x.json2

fn test_media_history_classifies_images_and_videos_and_uses_the_forwards_message_id() {
	msg := ApiMsg{ id: 21, chat_id: 4, user: 'Alice' }
	photo := 'volt:file:v1:{"id":7,"is_image":true,"name":"photo.png"}'
	blurred := 'volt:file:v1:{"id":8,"blurred":true,"name":"hidden.png"}'
	video := 'volt:file:v1:{"id":10,"is_video":true,"mime":"video/mp4","name":"clip.mp4"}'
	forwarded_video := 'volt:forward:v1:' + json2.encode(ForwardedMedia{ sender: 'Bob', text: video })
	pdf := 'volt:file:v1:{"id":9,"name":"notes.pdf"}'
	forwarded := 'volt:forward:v1:' + json2.encode(ForwardedMedia{ sender: 'Bob', text: blurred })
	assert is_media_message(msg_item(msg, photo))
	assert is_media_message(msg_item(msg, blurred))
	assert is_media_message(msg_item(msg, video))
	assert msg_item(msg, video).file.is_video_message()
	assert !msg_item(msg, video).file.shows_inline()
	assert is_media_message(msg_item(msg, forwarded_video))
	assert msg_item(msg, forwarded_video).file.is_video_message()
	assert msg_item(msg, forwarded_video).id == msg.id
	assert !is_media_message(msg_item(msg, pdf))
	assert !is_media_message(msg_item(msg, 'A link: https://example.com/photo.png'))
	assert is_media_message(msg_item(msg, '<https://example.com/photo.jpg?key=123>'))
	item := msg_item(msg, forwarded)
	assert is_media_message(item)
	assert item.id == 21
	assert item.file.id == 8
	assert item.file.blurred
}

fn test_media_batches_keep_order_and_ignore_deleted_messages() {
	photo := FileInfo{ id: 8, is_image: true, mime: 'image/png' }
	mut a := App{}
	a.media.open = true
	apply_media_batch(mut a, MediaBatch{
		items:  [MsgItem{ id: 50, file: photo }, MsgItem{ id: 40, file: photo }]
		before: 40
	})
	update_media_message(mut a, MsgItem{ id: 40, revision: 1, is_deleted: true })
	apply_media_batch(mut a, MediaBatch{
		items: [MsgItem{ id: 40, file: photo }, MsgItem{ id: 30, file: photo }]
	})
	assert a.media.items.map(it.id) == [50, 30]
	assert !a.media.more
	apply_media_batch(mut a, MediaBatch{ cleared_id: 50 })
	assert a.media.items.len == 0
}

fn test_media_jump_marks_the_destination_and_cancels_a_pending_bottom_scroll() {
	mut a := App{
		msgs:          [MsgItem{ id: 15 }, MsgItem{ id: 24 }, MsgItem{}]
		scroll_bottom: 2
		keep_offset:   40
	}
	assert !select_media_message(mut a, 18)
	assert select_media_message(mut a, 24)
	assert a.media.highlight_id == 24
	assert a.media.scroll_id == 24
	assert a.scroll_bottom == 0
	assert a.keep_offset == 0
}
