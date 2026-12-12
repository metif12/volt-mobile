// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn test_bot_keyboard_rows_render_tappable_buttons_after_the_message() {
	raw := '{"inline_keyboard":[[{"text":"Confirm"},{"text":"Skip"}],[{"text":"Other"}]]}'
	item := msg_item(ApiMsg{ id: 4, chat_id: 7, user_id: -1, revision: 2, bot_keyboard: raw }, 'Choose')
	assert item.bot_keyboard.len == 2
	assert bot_keyboard_height(item) == 96
	buttons := bot_keyboard_buttons(&App{}, item, 12, 20, 240)
	assert buttons.map(it.id) == ['bot_callback:4:2:0:0', 'bot_callback:4:2:0:1', 'bot_callback:4:2:1:0']
	assert buttons.map(it.text) == ['Confirm', 'Skip', 'Other']
	assert buttons[0].frame.x == 12 && buttons[0].frame.y == 24
	assert buttons[0].frame.width == 118 && buttons[0].frame.height == 44
	assert buttons[1].frame.x == 134
	assert buttons[2].frame.width == 240 && buttons[2].frame.y == 72
}

fn test_bot_keyboard_is_hidden_on_tombstones_and_human_messages() {
	raw := '{"inline_keyboard":[[{"text":"Confirm"}]]}'
	assert message_bot_keyboard(ApiMsg{ user_id: -1, is_deleted: true, bot_keyboard: raw }).len == 0
	assert message_bot_keyboard(ApiMsg{ user_id: 1, bot_keyboard: raw }).len == 0
	// A user's message sent from an inline bot result keeps that bot's buttons.
	assert message_bot_keyboard(ApiMsg{ user_id: 1, via_bot_id: 3, bot_keyboard: raw }).len == 1
	assert message_bot_keyboard(ApiMsg{ user_id: -1, bot_keyboard: '-invalid-' }).len == 0
}
