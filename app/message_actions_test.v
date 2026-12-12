// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn test_message_actions_use_the_held_message_and_current_permissions() {
	msg := MsgItem{ id: 7, chat_id: 42, state: .sent, text: 'Hello', thread_reply_count: 3 }
	mut a := App{
		screen:                 .chat
		chat:                   ChatItem{ id: 42, can_pin: true }
		msgs:                   [msg]
		message_actions_target: msg.id
	}
	assert active_message_actions(a).map(it.id) == [
		'reaction_picker:7',
		'reply:7',
		'thread:7',
		'edit:7',
		'pin:7',
		'delete:7',
	]
	assert !accept_message_action(mut a, 'delete:8')
	assert a.message_actions_target == msg.id

	a.pin_pending[msg.id] = true
	assert !accept_message_action(mut a, 'pin:7')
	assert a.message_actions_target == msg.id
	assert accept_message_action(mut a, 'reply:7')
	assert a.message_actions_target == 0

	a.msgs = [MsgItem{ ...msg, state: .received, thread_reply_count: 0 }]
	a.chat = ChatItem{ id: 42 }
	a.message_actions_target = msg.id
	assert active_message_actions(a).map(it.id) == ['reaction_picker:7', 'reply:7']
	assert !accept_message_action(mut a, 'back')
	assert a.message_actions_target == 0

	a.message_actions_target = msg.id
	a.msgs.clear()
	assert !accept_message_action(mut a, 'delete:7')
	assert a.message_actions_target == 0
}

fn test_message_width_is_independent_of_available_actions() {
	text := 'A full-width message has room to fit more of its content on each line.'
	received := MsgItem{ id: 1, user: 'alice', text: text }
	own := MsgItem{ ...received, state: .sent, thread_reply_count: 3 }
	mut a := App{ chat: ChatItem{ can_pin: true } }
	mut layout := TranscriptLayout{}
	layout.update([received], 280, false, a.chat, a.emotes)
	received_row := layout.rows[0]
	layout.invalidate_from(0)
	layout.update([own], 280, false, a.chat, a.emotes)
	own_row := layout.rows[0]
	assert own_row.lines.len == received_row.lines.len
	assert own_row.body_w == received_row.body_w
	assert own_row.body_w > 200

	bubble := message_bubble(mut a, own, own_row, own.id.str(), 0, 0, false)
	assert bubble.long_press
	assert bubble.action_id == 'message_actions:1'
}
