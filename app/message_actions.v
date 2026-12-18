// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math
import ui

struct MessageAction {
	id      string
	label   string
	enabled bool = true
}

fn has_thread_action(a &App, msg MsgItem) bool {
	return a.chat.thread_id == 0 && msg.thread_reply_count > 0
}

fn active_message_actions(a &App) []MessageAction {
	id := a.message_actions_target
	i := message_index(a.msgs, id)
	if a.screen != .chat || id <= 0 || i == a.msgs.len || a.msgs[i].id != id {
		return []
	}
	msg := a.msgs[i]
	mut actions := []MessageAction{cap: 6}
	if !msg.is_deleted {
		actions << MessageAction{ id: 'reaction_picker:${id}', label: tr('Add reaction') }
		actions << MessageAction{ id: 'reply:${id}', label: tr('Reply') }
	}
	if has_thread_action(a, msg) {
		actions << MessageAction{
			id:    'thread:${id}'
			label: tr('Thread replies: {count}').replace('{count}', msg.thread_reply_count.str())
		}
	}
	if msg.can_edit() && thread_can_send(a) {
		actions << MessageAction{ id: 'edit:${id}', label: tr('Edit message') }
	}
	if a.chat.can_pin_message(msg) {
		actions << MessageAction{
			id:      'pin:${id}'
			label:   if msg.pinned_at > 0 { tr('Unpin message') } else { tr('Pin message') }
			enabled: !a.pin_pending[id]
		}
	}
	if platform_can_save_to_gallery() {
		if _ := local_message_media(msg) {
			actions << MessageAction{ id: 'save_to_gallery:${id}', label: tr('Save to gallery') }
		}
	}
	if a.chat.can_delete_message(msg, a.is_admin) {
		actions << MessageAction{ id: 'delete:${id}', label: tr('Delete message') }
	}
	return actions
}

// Only an available action for the held message can pass through to the chat handler.
fn accept_message_action(mut a App, id string) bool {
	if id in ['back', 'cancel_message_actions', 'cancel_message_actions_backdrop'] {
		a.message_actions_target = 0
		return false
	}
	actions := active_message_actions(a)
	selected := actions.any(it.id == id && it.enabled)
	if selected || actions.len == 0 {
		a.message_actions_target = 0
	}
	return selected
}

fn message_actions_dialog(actions []MessageAction, b ui.Rect, top f64, bottom f64) ui.Element {
	width := math.min(320.0, b.width - 2 * pad)
	button_h := 44.0
	gap := 4.0
	heading_h := 40.0
	footer_h := 60.0
	rows_h := actions.len * (button_h + gap) - gap
	list_h := math.max(0.0, math.min(rows_h, b.height - top - bottom - 2 * pad - heading_h - footer_h))
	height := heading_h + list_h + footer_h
	y := top + math.max(0.0, (b.height - top - bottom - height) / 2)
	mut rows := []ui.Element{cap: actions.len}
	for i, action in actions {
		rows << secondary_button(action.id, action.label, ui.rect(0, i * (button_h + gap), width - 24,
			button_h), action.enabled)
	}
	return ui.view('message_actions_dialog', b, ui.BoxStyle{ transparent: true }, [
		ui.Element{
			...ui.button('cancel_message_actions_backdrop', '', b, ui.BoxStyle{ bg: 0x000000, opacity: 0.4 },
				ui.TextStyle{})
			accessibility_role: 'presentation'
		},
		ui.view('message_actions_panel', ui.rect((b.width - width) / 2, y, width, height), box(theme().panel, 12), [
			label(tr('Message actions'), ui.rect(12, 8, width - 24, 28), centered(theme().text, 16, true)),
			ui.scroll('message_actions_list', ui.rect(12, heading_h, width - 24, list_h), theme().panel, rows),
			link_button('cancel_message_actions', tr('Cancel'), ui.rect(12, heading_h + list_h + 4,
				width - 24, button_h), theme().accent),
		]),
	])
}
