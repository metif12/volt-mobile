module main

import math
import ui2

const reply_quote_h = 80.0
const reply_quote_max_w = 286.0
const reply_line_h = 36.0
const reply_gap = 4.0
const reply_action_w = 32.0
const reply_olive = u32(0x657726)
const reply_pale = u32(0xf1f2eb)

fn message_text_style(msg MsgItem, color u32) ui2.TextStyle {
	if msg.reply_to_id > 0 {
		return ui2.TextStyle{ color: color, font_family: 'monospace', size: 24 }
	}
	return style(color, text_size, false)
}

fn reply_action(id int, x f64, y f64, over_image bool) ui2.Element {
	background := if over_image { box(c_panel, 6) } else { ui2.BoxStyle{ transparent: true } }
	return ui2.Element{
		...ui2.button('reply:${id}', '↩', ui2.rect(x, y, reply_action_w, line_h), background,
			centered(if over_image { c_text } else { c_dim }, 16, false))
		accessibility_label: 'Reply'
	}
}

fn begin_reply(mut a App, id int) {
	i := message_index(a.msgs, id)
	if a.screen != .chat || id <= 0 || i == a.msgs.len || a.msgs[i].id != id {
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
	i := message_index(a.msgs, msg.id)
	loaded := i < a.msgs.len && a.msgs[i].id == msg.id
	previous := reply_source(a, msg.id)
	if previous.is_deleted || previous.revision >= msg.revision {
		return
	}
	if msg.is_deleted {
		a.reply_sources[msg.id] = msg
		if a.reply_to_id == msg.id {
			a.reply_to_id = 0
		}
		if a.reaction_target == msg.id {
			a.reaction_target = 0
		}
		if loaded {
			a.msgs.delete(i)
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

fn reply_preview(source MsgItem) (string, string) {
	if source.is_deleted {
		return 'Original message', 'Message deleted'
	}
	if source.id == 0 {
		return 'Original message', 'Loading…'
	}
	if source.user == '' {
		return 'Original message', 'Message unavailable'
	}
	author := source.user.trim_string_left('tg ')
	if source.text.starts_with('volt:forward:v1:') {
		return author, 'Forwarded message'
	}
	return author, source.text.fields().join(' ')
}

fn reply_quote(id string, source MsgItem, x f64, y f64, width f64) ui2.Element {
	w := math.min(reply_quote_max_w, width)
	stripe := 6.0 / w
	// Two stops at the same position keep the stripe sharp and clipped to the card.
	bg := ui2.BoxStyle{
		bg:       reply_pale
		radius:   12
		gradient: ui2.linear_gradient(0, ui2.gradient_stop(reply_olive, 0),
			ui2.gradient_stop(reply_olive, stripe), ui2.gradient_stop(reply_pale, stripe),
			ui2.gradient_stop(reply_pale, 1))
	}
	author, text := reply_preview(source)
	name_style := ui2.TextStyle{
		color:       reply_olive
		font_family: 'monospace'
		size:        24
	}
	text_style := ui2.TextStyle{
		...name_style
		color: 0
	}
	return ui2.view(id, ui2.rect(x, y, w, reply_quote_h), bg, [
		label(author, ui2.rect(18, 4, w - 30, reply_line_h), name_style),
		label(text, ui2.rect(18, 4 + reply_line_h, w - 30, reply_line_h), text_style),
	])
}
