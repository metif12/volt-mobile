// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math
import ui

const edited_message_h = 16.0

struct MessageEdit {
mut:
	message MsgItem
	saving  bool
	error   string
}

fn editable_message_text(text string) bool {
	return text.trim_space() != '' && !text.starts_with('volt:file:v1:')
		&& !text.starts_with('volt:forward:v1:')
}

fn (m MsgItem) can_edit() bool {
	return m.id > 0 && m.state == .sent && !m.is_deleted && !m.decrypt_failed
		&& m.file.id == 0 && m.call_duration_ms == 0 && editable_message_text(m.text)
}

fn begin_message_edit(mut a App, id int) {
	if a.screen != .chat || a.message_edit.message.id > 0 || !thread_can_send(a) || id <= 0 {
		return
	}
	i := message_index(a.msgs, id)
	if i == a.msgs.len || a.msgs[i].id != id || !a.msgs[i].can_edit() || a.msgs[i].user_id != a.user_id {
		return
	}
	stop_composer_typing(mut a)
	a.message_edit = MessageEdit{ message: a.msgs[i] }
	$if android {
		volt_focus('message_edit_text')
	} $else {
		scope := a.reply_scope
		volt_after(0, fn [id, scope] () {
			a := app()
			if a.reply_scope == scope && a.message_edit.message.id == id {
				volt_focus('message_edit_text')
			}
		})
	}
}

fn close_message_edit(mut a App) {
	if a.message_edit.message.id > 0 {
		a.message_edit = MessageEdit{}
		volt_dismiss_keyboard()
	}
}

fn save_message_edit(mut a App) {
	message := a.message_edit.message
	if message.id == 0 || a.message_edit.saving || !thread_can_send(a) {
		return
	}
	text := expand_sticker_shortcodes(volt_text('message_edit_text').trim_space(), a.stickers.installed,
		a.emotes)
	if !editable_message_text(text) {
		a.message_edit.error = 'Enter a text message.'
		return
	}
	if text == message.text.trim_space() {
		close_message_edit(mut a)
		return
	}
	a.message_edit.saving = true
	a.message_edit.error = ''
	gen := a.session_gen
	scope := a.reply_scope
	chat := a.chat
	c := a.crypto()
	message_id := message.id
	spawn fn [gen, scope, chat, c, message_id, text] () {
		mut cr := c
		api := c.api
		updated := cr.write_message(chat, text, fn [api, chat, message_id] (body string) !ApiMsg {
			raw := api.edit_message(chat.id, message_id, body)!
			if raw.id != message_id {
				return error('Message edit was not confirmed')
			}
			return raw
		}) or {
			post(gen, fn [scope, message_id] (mut a App) {
				if a.reply_scope == scope && a.message_edit.message.id == message_id {
					a.message_edit.saving = false
					a.message_edit.error = 'Could not save the edit. Try again.'
				}
			})
			return
		}
		post(gen, fn [scope, message_id, updated] (mut a App) {
			if a.reply_scope == scope && a.message_edit.message.id == message_id {
				close_message_edit(mut a)
			}
			apply_message_change(mut a, updated)
		})
	}()
}

fn message_edit_dialog(a &App, b ui.Rect) ui.Element {
	edit := a.message_edit
	width := math.min(360.0, b.width - 2 * pad)
	field_w := width - 32
	visible_h := b.height - a.bottom_inset
	error_h := if edit.error == '' { 0.0 } else { 34.0 }
	field_h := math.clamp(visible_h - 136 - error_h, 44.0, 136.0)
	button_y := 56 + field_h + error_h
	height := button_y + 56
	button_w := (field_w - 8) / 2
	title := tr('Edit message')
	mut fields := [
		label(title, ui.rect(16, 12, field_w, 28), style(theme().text, 17, true)),
		ui.Element{
			...ui.text_area('message_edit_text', edit.message.text, ui.rect(16, 44, field_w,
				field_h), field_box(), style(theme().text, 15, false))
			accessibility_label: title
			padding_left:        8
			readonly:            edit.saving
			enabled:             !edit.saving
		},
		secondary_button('cancel_message_edit', tr('Cancel'), ui.rect(16, button_y,
			button_w, 44), !edit.saving),
		primary_button('save_message_edit', if edit.saving { tr('Saving…') } else { tr('Save') },
			ui.rect(24 + button_w, button_y, button_w, 44), !edit.saving),
	]
	if error_h > 0 {
		fields << label(tr(edit.error), ui.rect(16, 50 + field_h, field_w, error_h),
			ui.TextStyle{ color: theme().danger, size: 13, lines: 2 })
	}
	return ui.view('message_edit_dialog', b, ui.BoxStyle{ transparent: true }, [
		ui.Element{
			...ui.button('cancel_message_edit_backdrop', '', b, ui.BoxStyle{ bg: 0x000000, opacity: 0.4 },
				ui.TextStyle{})
			accessibility_role: 'presentation'
		},
		ui.view('message_edit_panel', ui.rect((b.width - width) / 2,
			math.max(pad, (visible_h - height) / 2), width, height), box(theme().panel, 12), fields),
	])
}
