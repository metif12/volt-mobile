module main

import math
import ui2

const delete_action_w = 32.0

struct MessageDelete {
mut:
	message MsgItem
	busy    bool
	failed  bool
}

fn (chat ChatItem) can_delete_message(msg MsgItem) bool {
	return msg.id > 0 && !msg.is_deleted && (chat.is_dm || msg.state == .sent)
}

fn message_action_width(chat ChatItem, msg MsgItem) f64 {
	base := if msg.id > 0 && !msg.is_deleted { reaction_action_w + reply_action_w } else { 0.0 }
	edit := if msg.can_edit() { edit_action_w } else { 0.0 }
	delete := if chat.can_delete_message(msg) { delete_action_w } else { 0.0 }
	pin := if chat.can_pin_message(msg) { pin_action_w } else { 0.0 }
	return base + edit + delete + pin + thread_action_width(msg)
}

fn message_change_label(msg MsgItem) string {
	return if msg.is_deleted {
		tr('Message deleted')
	} else if msg.pinned_at > 0 && msg.edited_at > 0 {
		tr('Pinned') + ' · ' + tr('Edited')
	} else if msg.pinned_at > 0 {
		tr('Pinned')
	} else if msg.edited_at > 0 {
		tr('Edited')
	} else {
		''
	}
}

fn begin_message_delete(mut a App, id int) {
	if a.screen != .chat || id <= 0 || a.message_delete.message.id > 0 {
		return
	}
	i := message_index(a.msgs, id)
	if i == a.msgs.len || a.msgs[i].id != id || !a.chat.can_delete_message(a.msgs[i]) {
		return
	}
	stop_composer_typing(mut a)
	volt_dismiss_keyboard()
	a.message_delete = MessageDelete{ message: a.msgs[i] }
}

fn confirm_message_delete(mut a App) {
	msg := a.message_delete.message
	if msg.id == 0 || a.message_delete.busy {
		return
	}
	a.message_delete.busy = true
	a.message_delete.failed = false
	gen := a.session_gen
	scope := a.reply_scope
	c := a.crypto()
	spawn fn [gen, scope, c, msg] () {
		mut cr := c
		raw := c.api.delete_message(msg.chat_id, msg.id, c.is_admin) or {
			post(gen, fn [scope, msg] (mut a App) {
				if a.reply_scope == scope && a.message_delete.message.id == msg.id {
					if a.reply_sources[msg.id].is_deleted {
						a.message_delete = MessageDelete{}
					} else {
						a.message_delete.busy = false
						a.message_delete.failed = true
					}
				}
			})
			return
		}
		deleted := if raw.id == msg.id && raw.is_deleted {
			cr.decrypt_item(raw, mut map[string]bool{})
		} else {
			// Older servers confirm deletion with only a status.
			MsgItem{ ...msg, is_deleted: true, text: '', file: FileInfo{}, reactions: [], revision: msg.revision + 1 }
		}
		post(gen, fn [scope, deleted] (mut a App) {
			if a.reply_scope == scope && a.message_delete.message.id == deleted.id {
				a.message_delete = MessageDelete{}
			}
			apply_message_change(mut a, deleted)
		})
	}()
}

// Socket tombstones have no body. Retrieve it through the admin-only history
// lookup, only for the open conversation.
fn receive_message_change(mut a App, msg MsgItem) {
	if !a.is_admin || !msg.is_deleted {
		apply_message_change(mut a, msg)
		return
	}
	if a.screen != .chat || a.chat.id != msg.chat_id
		|| (msg.thread_id != a.chat.thread_id && msg.id != a.chat.thread_id) {
		return
	}
	if previous := a.reply_sources[msg.id] {
		if previous.is_deleted && previous.revision >= msg.revision && previous.text != '' {
			return
		}
	}
	gen := a.session_gen
	scope := a.reply_scope
	c := a.crypto()
	spawn fn [gen, scope, c, msg] () {
		mut cr := c
		updated := if raw := c.api.deleted_message(msg.chat_id, msg.id) {
			cr.decrypt_item(raw, mut map[string]bool{})
		} else {
			msg
		}
		post(gen, fn [scope, updated] (mut a App) {
			if a.reply_scope == scope {
				apply_message_change(mut a, updated)
			}
		})
	}()
}

fn deleted_message_box() ui2.BoxStyle {
	return bordered_box(0x62272d, 8, 0x9c424a)
}

fn deleted_message_preview(chat ChatItem, msg MsgItem) string {
	_, preview := reply_preview(chat, MsgItem{ ...msg, is_deleted: false })
	return preview
}

fn message_delete_dialog(a &App, b ui2.Rect) ui2.Element {
	delete := a.message_delete
	width := math.min(360.0, b.width - 2 * pad)
	field_w := width - 32
	button_w := (field_w - 8) / 2
	height := if delete.failed { 190.0 } else { 158.0 }
	author, preview := reply_preview(a.chat, delete.message)
	mut fields := [
		label(tr('Delete message?'), ui2.rect(16, 12, field_w, 28), style(c_text, 17, true)),
		label(tr('Delete this message for everyone.'), ui2.rect(16, 42, field_w, 30),
			ui2.TextStyle{ color: c_dim, size: 14, lines: 2 }),
		label('${author}: ${preview}', ui2.rect(16, 72, field_w, 22), style(c_text, 14, false)),
		secondary_button('cancel_message_delete', tr('Cancel'), ui2.rect(16, height - 60, button_w,
			44), !delete.busy),
		ui2.Element{
			...ui2.button('confirm_message_delete', if delete.busy {
				tr('Deleting…')
			} else {
				tr('Delete')
			},
				ui2.rect(24 + button_w, height - 60, button_w, 44), deleted_message_box(),
				centered(c_text, 15, true))
			enabled: !delete.busy
		},
	]
	if delete.failed {
		fields << label(tr('Could not delete the message. Try again.'), ui2.rect(16, 98, field_w, 30),
			ui2.TextStyle{ color: c_danger, size: 13, lines: 2 })
	}
	return ui2.view('message_delete_dialog', b, ui2.BoxStyle{ transparent: true }, [
		ui2.Element{
			...ui2.button('cancel_message_delete_backdrop', '', b, ui2.BoxStyle{ bg: 0x000000, opacity: 0.4 },
				ui2.TextStyle{})
			accessibility_role: 'presentation'
		},
		ui2.view('message_delete_panel', ui2.rect((b.width - width) / 2,
			math.max(pad, (b.height - a.bottom_inset - height) / 2), width, height), box(c_panel, 12), fields),
	])
}
