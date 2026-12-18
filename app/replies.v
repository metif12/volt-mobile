// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math
import ui

const reply_quote_h = 44.0
const reply_quote_max_w = 286.0
const reply_gap = 4.0

fn begin_reply(mut a App, id int) {
	i := message_index(a.msgs, id)
	if a.screen != .chat || id <= 0 || i == a.msgs.len || a.msgs[i].id != id || a.msgs[i].is_deleted {
		return
	}
	a.reply_to_id = id
	volt_focus('composer')
}

fn reply_source(a &App, id int) MsgItem {
	cached := a.reply_sources[id]
	i := message_index(a.msgs, id)
	if !cached.is_deleted && i < a.msgs.len && a.msgs[i].id == id
		&& a.msgs[i].revision >= cached.revision {
		return a.msgs[i]
	}
	return cached
}

// A reply can point beyond the current page. Reuse the transcript when possible
// and request each missing original once during the current chat visit.
fn load_reply_sources(mut a App, items []MsgItem) {
	mut missing := []int{}
	for m in items {
		id := m.reply_to_id
		if id <= 0 || id in a.reply_sources || reply_source(a, id).id > 0 {
			continue
		}
		a.reply_sources[id] = MsgItem{}
		missing << id
	}
	if missing.len == 0 {
		return
	}
	gen := a.session_gen
	scope := a.reply_scope
	chat_id := a.chat.id
	c := a.crypto()
	spawn fn [gen, scope, chat_id, c, missing] () {
		mut cr := c
		mut tried := map[string]bool{}
		for id in missing {
			source := if raw := cr.api.reply_source(chat_id, id) {
				cr.decrypt_item(raw, mut tried)
			} else {
				MsgItem{ id: id }
			}
			post(gen, fn [scope, id, source] (mut a App) {
				if a.reply_scope == scope && a.reply_sources[id].id == 0 {
					a.reply_sources[id] = source
				}
			})
		}
	}()
}

fn apply_message_change(mut a App, msg MsgItem) {
	if a.screen != .chat || a.chat.id != msg.chat_id {
		return
	}
	if a.chat_pins.items.any(it.id == msg.id) || msg.pinned_at > 0 {
		chat_pins_changed(mut a)
	}
	if msg.id == a.chat.thread_id {
		update_thread_root(mut a, msg)
		return
	}
	if msg.thread_id != a.chat.thread_id {
		return
	}
	i := message_index(a.msgs, msg.id)
	loaded := i < a.msgs.len && a.msgs[i].id == msg.id
	update_media_message(mut a, msg)
	update_search_message(mut a, msg)
	previous := reply_source(a, msg.id)
	if previous.revision > msg.revision || (previous.is_deleted && !msg.is_deleted)
		|| (previous.revision == msg.revision && (!msg.is_deleted
		|| (previous.is_deleted && (!a.is_admin || previous.text != '' || msg.text == '')))) {
		return
	}
	if a.voice_playback.message_id == msg.id && a.voice_playback.file_id != msg.file.id {
		stop_voice_playback(mut a)
	}
	if a.voice_transcript.message_id == msg.id && (msg.is_deleted || a.voice_transcript.file_id != msg.file.id) {
		close_voice_transcript(mut a)
	}
	if msg.is_deleted {
		a.reply_sources[msg.id] = msg
		if a.message_edit.message.id == msg.id {
			close_message_edit(mut a)
		}
		if a.message_delete.message.id == msg.id && !a.message_delete.busy {
			a.message_delete = MessageDelete{}
		}
		if a.reply_to_id == msg.id {
			a.reply_to_id = 0
		}
		if a.reaction_target == msg.id {
			a.reaction_target = 0
		}
		if loaded {
			if a.is_admin {
				a.msgs[i] = msg
			} else {
				a.msgs.delete(i)
			}
			a.transcript_layout.invalidate_from(i)
		}
	} else if previous.user != '' {
		a.reply_sources[msg.id] = msg
		if loaded {
			a.msgs[i] = msg
			a.transcript_layout.invalidate_from(i)
		}
	}
}

fn reply_preview(chat ChatItem, source MsgItem) (string, string) {
	if source.is_deleted {
		return tr('Original message'), tr('Message deleted')
	}
	if source.id == 0 {
		return tr('Original message'), tr('Loading…')
	}
	if source.user == '' {
		return tr('Original message'), tr('Message unavailable')
	}
	author := chat.message_name(source)
	if source.text.starts_with('volt:forward:v1:') {
		return author, tr('Forwarded message')
	}
	return author, sticker_shortcodes(display_message_text(source, app().active_language)).fields().join(' ')
}

@[params]
struct ReplyQuoteView {
	show_deleted bool
}

fn reply_quote(mut a App, id string, target int, source MsgItem, x f64, y f64, width f64, view ReplyQuoteView) ui.Element {
	w := math.min(reply_quote_max_w, width)
	stripe := math.min(4.0 / w, 1.0)
	// Two stops at the same position keep the stripe sharp and clipped to the card.
	show_deleted := view.show_deleted && source.is_deleted
	bg := if show_deleted {
		deleted_message_box()
	} else { ui.BoxStyle{
		bg:       theme().panel
		radius:   8
		gradient: ui.linear_gradient(0, ui.gradient_stop(theme().accent, 0),
			ui.gradient_stop(theme().accent, stripe), ui.gradient_stop(theme().panel, stripe),
			ui.gradient_stop(theme().panel, 1))
	} }
	author, text := if show_deleted {
		tr('Message deleted'), deleted_message_preview(a.chat, source)
	} else {
		reply_preview(a.chat, source)
	}
	frame := ui.rect(x, y, w, reply_quote_h)
	mut content := []ui.Element{}
	mut left := 12.0
	// Quotes never reveal hidden media or acknowledge an ephemeral attachment.
	if w >= 96 && source.id > 0 && source.user != '' && !source.is_deleted
		&& !source.decrypt_failed && source.file.shows_inline() && !source.file.blurred {
		chat_id := if source.chat_id > 0 { source.chat_id } else { a.chat.id }
		st := image_state(mut a, chat_id, source.file)
		if st.status == .ready {
			content << ui.image('', st.path, ui.rect(left, 6, 32, 32))
			left += 38
		}
	}
	content << label(author, ui.rect(left, 4, w - left - 10, 18), style(theme().accent_text, 12, true))
	content << label(text, ui.rect(left, 22, w - left - 10, 18), style(theme().dim, 12, false))
	if target > 0 {
		return ui.Element{
			...ui.button_view(id, frame, bg, content)
			action_id:           'reply_jump:${target}'
			accessibility_label: '${author}: ${text}'
		}
	}
	return ui.view(id, frame, bg, content)
}
