// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math
import ui

fn test_reply_quote_uses_the_latest_visible_original() {
	mut a := App{
		screen:      .chat
		chat:        ChatItem{ id: 12 }
		reply_to_id: 23
		msgs:        [
			MsgItem{ id: 23, chat_id: 12, user: 'Anton', text: 'qr код работает?' },
			MsgItem{ id: 24, chat_id: 12, user: 'Vera', text: 'Ну и молодец)', reply_to_id: 23 },
		]
	}
	name, text := reply_preview(a.chat, reply_source(a, 23))
	assert name == 'Anton'
	assert text == 'qr код работает?'
	apply_message_change(mut a, MsgItem{ ...a.msgs[0], text: 'Edited', revision: 1 })
	assert reply_source(a, 23).text == 'Edited'
	apply_message_change(mut a, MsgItem{ ...a.msgs[0], text: '', revision: 2, is_deleted: true })
	assert a.reply_to_id == 0
	assert a.msgs.len == 1
	assert a.msgs[0].reply_to_id == 23
	_, deleted := reply_preview(a.chat, reply_source(a, 23))
	assert deleted == 'Message deleted'
}

fn test_transcript_reply_quote_targets_original_message() {
	source := MsgItem{ id: 23, chat_id: 12, user: 'Anton', text: 'Original' }
	mut a := App{
		screen: .chat
		chat:   ChatItem{ id: 12 }
		msgs:   [source, MsgItem{ id: 24, chat_id: 12, reply_to_id: 23 }]
	}
	quote := reply_quote('quote:24', a.msgs[1].reply_to_id, a.chat, source, 0, 0, 100)
	assert quote.action_id == 'reply_jump:23'
	assert reply_quote('reply_draft', 0, a.chat, source, 0, 0, 100).action_id == ''
	jump_to_chat_message(mut a, quote.action_id.all_after(':').int())
	assert a.media.scroll_id == 23
	assert a.media.highlight_id == 23
	apply_message_change(mut a, MsgItem{ ...source, revision: 1, is_deleted: true })
	jump_to_chat_message(mut a, 23)
	assert a.media.scroll_id == 0
	assert a.status == 'Message unavailable.'
}

fn test_parse_live_message_accepts_chat_messages() {
	msg := parse_live_message('{"id":7,"user":"alice","user_id":3,"time":1700000000,"chat_id":42,"text":"enc:v1:{}","is_dm":true,"server_id":0}') or {
		assert false
		return
	}
	assert msg.id == 7
	assert msg.chat_id == 42
	assert msg.user == 'alice'
	assert !msg.author_is_premium
}

fn test_parse_live_message_skips_other_frames() {
	assert parse_live_message('pong') == none
	assert parse_live_message('{"call_type":"ring","chat_id":42,"from_username":"bob"}') == none
	assert parse_live_message('{"from_user_id":3,"to_user_id":4}') == none
}

fn test_only_own_confirmed_text_messages_are_editable() {
	own := MsgItem{ id: 7, user_id: 3, text: 'first\nsecond', state: .sent }
	assert own.can_edit()
	assert !MsgItem{ ...own, state: .received }.can_edit()
	assert !MsgItem{ ...own, id: 0, state: .pending }.can_edit()
	assert !MsgItem{ ...own, is_deleted: true }.can_edit()
	assert !MsgItem{ ...own, decrypt_failed: true }.can_edit()
	assert !MsgItem{ ...own, file: FileInfo{ id: 1 } }.can_edit()
	assert !editable_message_text('volt:forward:v1:{}')
	assert !editable_message_text('volt:file:v1:{}')
	assert !editable_message_text(' \n ')
}

fn test_message_deletion_matches_channel_and_dm_permissions() {
	message := MsgItem{ id: 7, user_id: 3, state: .received }
	channel := ChatItem{}
	dm := ChatItem{ is_dm: true }
	assert !channel.can_delete_message(message, false)
	assert channel.can_delete_message(MsgItem{ ...message, state: .sent }, false)
	assert dm.can_delete_message(message, false)
	assert !dm.can_delete_message(MsgItem{ ...message, is_deleted: true }, false)
	assert !dm.can_delete_message(MsgItem{ ...message, id: 0, state: .pending }, false)
	assert channel.can_delete_message(message, true)
	assert !channel.can_delete_message(MsgItem{ ...message, is_deleted: true }, true)
}

fn test_deleted_message_is_red_for_admin_and_absent_for_regular_user() {
	original := MsgItem{ id: 7, user: 'alice', user_id: 3, chat_id: 42, text: 'original' }
	tombstone := MsgItem{ ...original, is_deleted: true, text: '', revision: 1 }
	admin_copy := MsgItem{ ...tombstone, text: original.text }
	mut a := App{ screen: .chat, chat: ChatItem{ id: 42 }, msgs: [original] }
	apply_message_change(mut a, tombstone)
	merge_history(mut a, [original])
	assert a.msgs.len == 0
	a.is_admin = true
	a.reply_sources.clear()
	merge_history(mut a, [original])
	apply_message_change(mut a, tombstone)
	apply_message_change(mut a, admin_copy)
	apply_message_change(mut a, tombstone)
	assert a.msgs.len == 1
	assert a.msgs[0].text == original.text
	a.transcript_layout.update(a.msgs, 300, false, a.chat, a.emotes)
	bubble := message_bubble(mut a, a.msgs[0], a.transcript_layout.rows[0], '7', 0, 0, false)
	assert bubble.box.bg == deleted_message_box().bg
	assert bubble.children.any(it.text == 'Message deleted')
}

fn test_newer_edit_replaces_message_and_keeps_edited_timestamp() {
	original := MsgItem{ id: 7, user: 'alice', user_id: 3, chat_id: 42, thread_id: 1, text: 'old' }
	mut a := App{
		screen: .chat
		chat:   ChatItem{ id: 42, thread_id: 1 }
		msgs:   [original]
	}
	change := parse_message_change('{"event":"message_updated","chat_id":42,"message":{"id":7,"user":"alice","user_id":3,"chat_id":42,"thread_id":1,"text":"new","revision":2,"edited_at":1700000000}}') or {
		panic('expected a message update')
	}
	apply_message_change(mut a, msg_item(change.message, change.message.text))
	apply_message_change(mut a, MsgItem{ ...original, text: 'stale', revision: 1 })
	assert a.msgs[0].text == 'new'
	assert a.msgs[0].edited_at == 1700000000
	assert reply_source(a, 7).text == 'new'
}

fn test_transcript_renders_premium_author_badges() {
	raw := parse_live_message('{"id":7,"user":"alice","user_id":3,"time":1700000000,"chat_id":42,"text":"hello","author_is_premium":true}') or {
		panic('expected a chat message')
	}
	msg := msg_item(raw, raw.text)
	mut a := App{
		emotes: {'party': true}
	}
	mut layout := TranscriptLayout{}
	regular := MsgItem{ ...msg, author_is_premium: false }
	layout.update([regular], 300, false, a.chat, a.emotes)
	regular_width := layout.rows[0].body_w
	layout.invalidate_from(0)
	layout.update([msg], 300, false, a.chat, a.emotes)
	assert layout.rows[0].body_w == regular_width + premium_badge_space(msg)
	bubble := message_bubble(mut a, msg, layout.rows[0], '7', 0, 0, false)
	assert bubble.children[1].text == '★'
	assert bubble.children[1].frame.x + bubble.children[1].frame.width <= bubble.children[2].frame.x

	custom_raw := parse_live_message('{"id":8,"user":"alice","user_id":3,"time":1700000000,"chat_id":42,"text":"hello","author_is_premium":true,"author_premium_emoji":":party:"}') or {
		panic('expected a chat message')
	}
	custom := msg_item(custom_raw, custom_raw.text)
	layout.update([msg, custom], 300, false, a.chat, a.emotes)
	assert layout.rows[1].starts_group
	custom_bubble := message_bubble(mut a, custom, layout.rows[1], '8', 0, 0, false)
	assert custom_bubble.children[1].image_path == 'asset:emotes/party.webp'
	assert premium_badge(':missing:', a.emotes, custom_bubble.children[1].frame).text == '★'
	assert premium_badge('🎉', a.emotes, custom_bubble.children[1].frame).text == '🎉'
}

fn test_merge_messages_dedupes_and_orders() {
	a := [MsgItem{
		id:   2
		text: 'two'
	}, MsgItem{
		id:   5
		text: 'five'
	}]
	b := [MsgItem{
		id:   1
		text: 'one'
	}, MsgItem{
		id:   5
		text: 'dup'
	}]
	merged := merge_messages(a, b)
	assert merged.map(it.id) == [1, 2, 5]
	assert merged[2].text == 'five'
}

fn test_layout_transcript_reserves_image_height() {
	image := FileInfo{
		id:       3
		name:     'pasted-image.png'
		width:    560
		height:   400
		is_image: true
		mime:     'image/png'
	}
	msgs := [
		MsgItem{
			id:      1
			user:    'alice'
			user_id: 2
			time:    1000
			file:    image
		},
		MsgItem{
			id:      2
			user:    'alice'
			user_id: 2
			time:    1010
			file:    FileInfo{
				...image
				id: 4
			}
		},
	]
	mut layout := TranscriptLayout{}
	width := 280.0 + 2 * bubble_pad_x
	height := layout.update(msgs, width, false, ChatItem{}, {})
	rows := layout.rows
	// 560 x 400 shrinks to the 280-point limit: 280 x 200.
	assert rows[0].image_w == 280 && rows[0].image_h == 200
	assert rows[0].starts_group && !rows[1].starts_group
	assert rows[0].y == msg_margin
	assert rows[0].end - rows[0].y == 200 + message_meta_h + 2 * bubble_pad_y
	assert rows[1].y == rows[0].end + 3
	assert rows[1].end - rows[1].y == 200 + 2 * bubble_pad_y
	assert height == rows[1].end + msg_margin
}

fn test_layout_aligns_outgoing_text_and_images_until_left_alignment_is_enabled() {
	msgs := [
		MsgItem{ id: 1, user_id: 2, text: 'Incoming' },
		MsgItem{ id: 2, user_id: 3, text: 'Hi', reply_to_id: 1, state: .sent },
		MsgItem{
			id:      3
			user_id: 3
			state:   .sent
			file:    FileInfo{ id: 1, width: 560, height: 400, is_image: true, mime: 'image/png' }
		},
		MsgItem{ user_id: 3, text: 'Retry me', state: .failed },
	]
	width := 240.0
	mut layout := TranscriptLayout{}
	layout.update(msgs, width, false, ChatItem{}, {})
	assert layout.rows.map(it.right_aligned) == [false, true, true, true]
	assert layout.rows[0].body_w < width
	assert layout.rows[1].body_w <= width
	assert layout.rows[2].body_w + status_gap + status_w == width
	assert layout.rows[2].image_w == layout.rows[2].body_w - 2 * bubble_pad_x
	assert math.abs((layout.rows[2].end - layout.rows[2].y) -
		(layout.rows[2].image_h + 2 * bubble_pad_y)) < 0.001
	assert layout.rows[3].body_w < width
	failed_status := send_status(&App{}, MsgItem{ ...msgs[3], client_id: 'failed' },
		ui.rect(0, 0, status_w, line_h))
	assert failed_status.kind == .button && failed_status.action_id == 'resend:failed'
	right_widths := layout.rows.map(it.body_w)
	layout.update(msgs, width, true, ChatItem{}, {})
	assert layout.rows.all(!it.right_aligned)
	assert layout.rows.map(it.body_w) == right_widths
	layout.update(msgs, width, false, ChatItem{}, {})
	assert layout.rows[1].right_aligned
}

fn test_merge_messages_keeps_unsent_last_and_replaces_confirmed() {
	sending := MsgItem{
		text:      'hi'
		client_id: 'c1'
		state:     .pending
	}
	later := MsgItem{
		text:      'second'
		client_id: 'c2'
		state:     .pending
	}
	mut msgs := merge_messages([MsgItem{
		id: 4
	}, sending, later], [MsgItem{
		id: 9
	}])
	assert msgs.map(it.id) == [4, 9, 0, 0]
	assert msgs[2].client_id == 'c1' && msgs[3].client_id == 'c2'
	msgs = merge_messages(msgs, [MsgItem{
		id:        10
		text:      'hi'
		client_id: 'c1'
		state:     .sent
	}])
	assert msgs.map(it.id) == [4, 9, 10, 0]
	assert msgs[2].state == .sent && msgs[3].client_id == 'c2'
	// The REST reply after the socket echo changes nothing.
	again := merge_messages(msgs, [msgs[2]])
	assert again.map(it.id) == [4, 9, 10, 0]
}

fn test_live_message_reconciles_pending_send_and_ignores_duplicate_confirmation() {
	mut a := App{
		screen:  .chat
		user_id: 29
		chat:    ChatItem{ id: 42 }
		msgs:    [
			MsgItem{ id: 3, text: 'first' },
			MsgItem{ id: 11, text: 'later' },
			MsgItem{ user_id: 29, client_id: 'local', text: 'pending', state: .pending },
			MsgItem{ user_id: 29, client_id: 'next', text: 'next', state: .pending },
		]
	}
	a.transcript_layout.update(a.msgs, 280, false, a.chat, a.emotes)
	msg := MsgItem{
		id:        9
		chat_id:   42
		user_id:   29
		client_id: 'local'
		text:      'pending'
		state:     .sent
	}
	add_live_message(mut a, msg)
	assert a.msgs.map(it.id) == [3, 9, 11, 0]
	assert a.msgs.last().client_id == 'next'
	assert a.transcript_layout.rows.len == 1
	a.transcript_layout.update(a.msgs, 280, false, a.chat, a.emotes)
	a.scroll_bottom = 0
	add_live_message(mut a, msg)
	assert a.msgs.map(it.id) == [3, 9, 11, 0]
	assert a.transcript_layout.rows.len == 4
	assert a.scroll_bottom == 0
}

fn test_transcript_range_keeps_group_headers_and_limits_rows_for_long_history() {
	msgs := []MsgItem{len: 1000, init: MsgItem{ user_id: index % 2 + 1, text: 'Message' }}
	mut layout := TranscriptLayout{}
	height := layout.update(msgs, 280, false, ChatItem{}, {})
	assert height > 50_000
	assert layout.update(msgs, 280, false, ChatItem{}, {}) == height
	i := 500
	// Keep the whole bubble mounted when its metadata enters the overscan window.
	offset := layout.rows[i].y + 10 - 600
	first, end := transcript_range(layout.rows, offset, 400)
	assert first < i
	assert end == i + 1
	assert end - first < 20
	last_start, last_end := transcript_range(layout.rows, height - 400, 400)
	assert last_start > 980
	assert last_end == msgs.len
}

fn test_parse_read_event() {
	ev := parse_read_event('{"conversation":{"chat_id":0},"event":"read","server_id":0,"chat_id":42,"user_id":3,"user":"","message_id":17}') or {
		assert false
		return
	}
	assert ev.chat_id == 42 && ev.user_id == 3 && ev.message_id == 17
	assert parse_read_event('{"event":"typing","chat_id":42,"user_id":3}') == none
	assert parse_read_event('{"id":7,"user":"alice","chat_id":42,"text":"read"}') == none
}

fn test_live_message_carries_client_id() {
	msg := parse_live_message('{"id":7,"user":"alice","user_id":3,"time":1700000000,"chat_id":42,"text":"enc:v1:{}","client_id":"abc"}') or {
		assert false
		return
	}
	assert msg_item(msg, 'x').client_id == 'abc'
}

fn test_avatar_requests_are_deduplicated_and_ignore_invalidated_results() {
	mut a := App{api: Api{token: 'test'}}
	assert avatar_path(mut a, 0) == ''
	assert avatar_path(mut a, 42) == ''
	assert avatar_path(mut a, 42) == ''
	assert a.avatar_queue.len == 1
	old := a.avatar_queue[0]
	invalidate_avatar(mut a, 42)
	assert avatar_path(mut a, 42) == ''
	current := a.avatar_queue[1]

	apply_avatar(mut a, old, AvatarResult{state: AvatarState{path: 'old-avatar.img', retry_at: 1}})
	assert a.avatars[42].request == current.request
	assert a.avatars[42].path == ''

	apply_avatar(mut a, current, AvatarResult{state: AvatarState{path: 'new-avatar.img', revision: 5, retry_at: 1}})
	assert avatar_path(mut a, 42) == 'new-avatar.img'
	recheck := a.avatar_queue[2]
	assert recheck.revision == 5
	apply_avatar(mut a, recheck, AvatarResult{state: AvatarState{revision: 5, retry_at: 1}, unchanged: true})
	assert a.avatars[42].path == 'new-avatar.img'
	assert avatar_path(mut a, 42) == 'new-avatar.img'
	apply_avatar(mut a, a.avatar_queue[3], AvatarResult{state: AvatarState{retry_at: 1}})
	assert a.avatars[42].path == ''
}

fn test_avatar_identity_uses_the_dm_peer_or_saved_messages_owner() {
	assert chat_item(ApiChat{user1_id: 8, user2_id: 9, contact_user_id: 9}, true).avatar_user_id == 9
	assert chat_item(ApiChat{user1_id: 8, user2_id: 8}, true).avatar_user_id == 8
	assert chat_item(ApiChat{id: 9}, true).avatar_user_id == 0
}

fn test_transcript_uses_compact_bubbles_and_side_receipts_without_avatars() {
	bounds := ui.rect(0, 0, 390, 800)
	messages := [
		MsgItem{ id: 1, user: 'Alice', user_id: 8, text: 'Hello' },
		MsgItem{ id: 2, user: 'Bob', user_id: 9, text: 'Hi', state: .sent },
	]
	for chat in [
		ApiChat{ id: 1, user1_id: 8, user2_id: 9 },
		ApiChat{ id: 2, user1_id: 9, bot_id: 3 },
		ApiChat{ id: 3, user1_id: 9, user2_id: 9 },
		ApiChat{ id: 4, server_id: 2 },
		ApiChat{ id: 5 },
	] {
		mut a := App{ chat: chat_item(chat, true), msgs: messages, api: Api{ token: 'test' } }
		transcript := chat_screen(mut a, bounds, 0).filter(it.id == 'transcript_${chat.id}_0')[0]
		incoming := transcript.children.filter(it.id == 'bubble:1')[0].frame
		outgoing := transcript.children.filter(it.id == 'bubble:2')[0].frame
		receipt := transcript.children.filter(it.text == '✓')[0].frame
		assert transcript.children.len == 3
		assert a.avatar_queue.len == 0
		assert incoming.x == msg_margin
		assert receipt.x == outgoing.x + outgoing.width + status_gap
		assert receipt.x + receipt.width == bounds.width - msg_margin
		assert receipt.y >= outgoing.y
		assert receipt.y + receipt.height <= outgoing.y + outgoing.height
		assert a.transcript_layout.width == bounds.width - 2 * msg_margin
		a.mobile_messages_left = true
		left := chat_screen(mut a, bounds, 0).filter(it.id == 'transcript_${chat.id}_0')[0]
		left_outgoing := left.children.filter(it.id == 'bubble:2')[0].frame
		left_receipt := left.children.filter(it.text == '✓')[0].frame
		assert left_outgoing.x == msg_margin
		assert left_receipt.x == left_outgoing.x + left_outgoing.width + status_gap

		a.appearance.saved = ChatAppearance{ hide_chat_avatars: false }
		shown := chat_screen(mut a, bounds, 0).filter(it.id == 'transcript_${chat.id}_0')[0]
		assert shown.children.len == 5
		assert shown.children[0].frame.x == msg_margin
		assert shown.children.filter(it.id == 'bubble:1')[0].frame.x == msg_margin + msg_avatar_size + msg_avatar_gap
		a.appearance.saved = ChatAppearance{ hide_chat_avatars: true }
		hidden := chat_screen(mut a, bounds, 0).filter(it.id == 'transcript_${chat.id}_0')[0]
		assert hidden.children.len == 3
		assert hidden.children.filter(it.id == 'bubble:1')[0].frame.x == msg_margin
	}
}

fn test_contact_nickname_in_message_author_and_reply() {
	chat := ChatItem{
		contact_user_id: 17
		contact_nickname: 'Colleague'
	}
	peer := msg_item(ApiMsg{ id: 2, user_id: 17, user: 'alice', author_display_name: 'Alice A.' }, 'hello')
	assert chat.message_name(peer) == 'Colleague'
	author, _ := reply_preview(chat, peer)
	assert author == 'Colleague'
	assert search_matches_message(chat, peer, 'colleague')
	assert chat.message_name(MsgItem{ user_id: 18, user: 'alice' }) == 'alice'
	assert ChatItem{}.message_name(peer) == 'Alice A.'
	assert ChatItem{}.message_name(MsgItem{ user: 'tg Alice' }) == 'Alice'
}

fn test_account_display_name_fallback() {
	mut a := App{ username: 'alice' }
	assert a.visible_name() == 'alice'
	a.display_name.value = 'Alice A.'
	assert a.visible_name() == 'Alice A.'
	a.display_name.value = ''
	assert a.visible_name() == 'alice'

	peer := ApiChat{ name: 'alice', contact_user_id: 17, contact_display_name: 'Alice A.' }
	assert chat_item(peer, true).display_name() == 'Alice A.'
	assert chat_item(ApiChat{ ...peer, contact_nickname: 'Colleague' }, true).display_name() == 'Colleague'
	assert chat_item(ApiChat{ ...peer, contact_display_name: '' }, true).display_name() == 'alice'
}

fn test_large_uploads_wait_longer_for_the_server() {
	assert http_timeout_seconds(0) == http_timeout_seconds_default
	assert http_timeout_seconds(http_upload_body_bytes - 1) == http_timeout_seconds_default
	// A 20 MiB video can take the server more than 30 seconds to store.
	assert http_timeout_seconds(36 * 1024 * 1024) == http_timeout_seconds_upload
	assert http_timeout_seconds_upload > http_timeout_seconds_default
}
