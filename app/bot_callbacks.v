// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import json2
import math
import time
import ui

struct BotKeyboardButton {
	text string
}

struct BotKeyboardMarkup {
	inline_keyboard [][]BotKeyboardButton
}

struct BotCallbackState {
mut:
	serial     int
	chat_id    int
	message_id int
	pending    bool
	notice     string
	alert      bool
}

struct BotPressResponse {
	id string
}

struct BotPressStatus {
	failed     bool
	pending    bool
	text       string
	show_alert bool
}

const bot_button_height = 44.0
const bot_button_gap = 4.0

fn message_bot_keyboard(m ApiMsg) [][]BotKeyboardButton {
	if m.bot_keyboard == '' || m.is_deleted || (m.user_id >= 0 && m.via_bot_id <= 0) { return [] }
	markup := json2.decode[BotKeyboardMarkup](m.bot_keyboard) or { return [] }
	return markup.inline_keyboard
}

fn bot_keyboard_height(m MsgItem) f64 {
	return f64(m.bot_keyboard.len) * (bot_button_height + bot_button_gap)
}

fn bot_keyboard_buttons(a &App, m MsgItem, x f64, y f64, width f64) []ui.Element {
	mut elements := []ui.Element{}
	for r, row in m.bot_keyboard {
		if row.len == 0 { continue }
		cell_w := math.max(1.0, (width - f64(row.len - 1) * bot_button_gap) / f64(row.len))
		for c, button in row {
			frame := ui.rect(x + f64(c) * (cell_w + bot_button_gap),
				y + bot_button_gap + f64(r) * (bot_button_height + bot_button_gap), cell_w,
				bot_button_height)
			pending := a.bot_callback.pending && a.bot_callback.chat_id == m.chat_id
				&& a.bot_callback.message_id == m.id
			text_style := ui.TextStyle{
				color: if pending { theme().dim } else { theme().accent_text }
				size:  13
				bold:  true
				align: .center
				lines: 2
			}
			if pending {
				elements << ui.view('', frame, box(theme().input, 8), [
					label(button.text, ui.rect(0, 0, cell_w, bot_button_height), text_style),
				])
			} else {
				elements << ui.button('bot_callback:${m.id}:${m.revision}:${r}:${c}', button.text,
					frame, box(theme().input, 8), text_style)
			}
		}
	}
	return elements
}

fn press_bot_button(mut a App, action string) {
	if a.screen != .chat || a.chat.id <= 0
		|| (a.bot_callback.pending && a.bot_callback.chat_id == a.chat.id) {
		return
	}
	parts := action.split(':')
	if parts.len != 5 { return }
	message_id := parts[1].int()
	revision := parts[2].int()
	row := parts[3].int()
	column := parts[4].int()
	if !a.msgs.any(it.id == message_id && it.revision == revision && !it.is_deleted
		&& it.bot_keyboard.len > row) {
		return
	}
	serial := a.bot_callback.serial + 1
	chat_id := a.chat.id
	api := a.api
	gen := a.session_gen
	a.bot_callback = BotCallbackState{ serial: serial, chat_id: chat_id, message_id: message_id, pending: true }
	spawn fn [api, gen, serial, chat_id, message_id, revision, row, column] () {
		result := request_bot_callback(api, chat_id, message_id, revision, row, column) or {
			BotPressStatus{ failed: true }
		}
		post(gen, fn [chat_id, serial, result] (mut a App) {
			if a.bot_callback.serial != serial { return }
			a.bot_callback.pending = false
			if a.screen != .chat || a.chat.id != chat_id { return }
			a.bot_callback.notice = if result.failed {
				tr('Could not press this button. It may have changed.')
			} else if result.pending {
				tr('The bot didn’t respond.')
			} else {
				result.text
			}
			a.bot_callback.alert = result.show_alert && result.text != ''
		})
		if !result.show_alert {
			time.sleep(4500 * time.millisecond)
			post(gen, fn [serial] (mut a App) {
				if a.bot_callback.serial == serial { a.bot_callback.notice = '' }
			})
		}
	}()
}

fn request_bot_callback(api Api, chat_id int, message_id int, revision int, row int, column int) !BotPressStatus {
	path := '/chats/${chat_id}/messages/${message_id}/callbacks'
	press := api.post[BotPressResponse](path, json2.encode({
		'revision': revision
		'row':      row
		'column':   column
	}))!
	for _ in 0 .. 20 {
		status := api.get[BotPressStatus]('/bot-callbacks/${press.id}')!
		if !status.pending { return status }
		time.sleep(600 * time.millisecond)
	}
	return BotPressStatus{ pending: true }
}

fn bot_callback_feedback(state BotCallbackState, bounds ui.Rect, top f64) ui.Element {
	width := math.min(340.0, bounds.width - 32)
	x := (bounds.width - width) / 2
	if state.alert {
		return ui.view('', bounds, ui.BoxStyle{ bg: 0x000000, opacity: 0.4 }, [
			ui.view('', ui.rect(x, (bounds.height - 170) / 2, width, 170), box(theme().panel, 12), [
				label(state.notice, ui.rect(14, 12, width - 28, 94),
					ui.TextStyle{ color: theme().text, size: 14, align: .center, lines: 5 }),
				ui.button('dismiss_bot_callback', tr('OK'), ui.rect(14, 111, width - 28, 44),
					box(theme().input, 8), ui.TextStyle{ color: theme().accent_text, size: 14, align: .center }),
			]),
		])
	}
	return ui.view('', ui.rect(x, top + 62, width, 64), box(theme().input, 12), [
		label(state.notice, ui.rect(10, 5, width - 20, 54),
			ui.TextStyle{ color: theme().text, size: 13, align: .center, lines: 3 }),
	])
}
