// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import json2

fn (chat ChatItem) can_pin_message(msg MsgItem) bool {
	return chat.can_pin && msg.id > 0 && msg.thread_id == 0 && !msg.is_deleted
}

fn toggle_message_pin(mut a App, id int) {
	if a.screen != .chat || a.pin_pending[id] {
		return
	}
	i := message_index(a.msgs, id)
	if i == a.msgs.len || a.msgs[i].id != id || !a.chat.can_pin_message(a.msgs[i]) {
		return
	}
	msg := a.msgs[i]
	a.pin_pending[id] = true
	a.status = ''
	gen := a.session_gen
	scope := a.reply_scope
	c := a.crypto()
	spawn fn [gen, scope, c, msg] () {
		mut cr := c
		raw := c.api.set_message_pin(msg.chat_id, msg.id, msg.pinned_at == 0) or {
			post(gen, fn [scope, msg] (mut a App) {
				if a.reply_scope == scope {
					a.pin_pending.delete(msg.id)
					a.status = 'Could not change pin'
				}
			})
			return
		}
		updated := cr.decrypt_item(raw, mut map[string]bool{})
		post(gen, fn [scope, updated] (mut a App) {
			if a.reply_scope == scope {
				a.pin_pending.delete(updated.id)
				apply_message_change(mut a, updated)
			}
		})
	}()
}

fn (api Api) set_message_pin(chat_id int, message_id int, pinned bool) !ApiMsg {
	method := if pinned { 'PUT' } else { 'DELETE' }
	body := api.request(method, '/chats/${chat_id}/pins/${message_id}', '')!
	return json2.decode[ApiMsg](body)
}

// newest_pins keeps the pinned messages, the newest pin first.
fn newest_pins(pins []MsgItem) []MsgItem {
	mut pinned := pins.filter(it.pinned_at > 0)
	pinned.sort(a.pinned_at > b.pinned_at)
	return pinned
}

// next_pin_index moves the pinned bar to the previous pin, wrapping around.
fn next_pin_index(index int, count int) int {
	if count <= 0 {
		return 0
	}
	return (index + 1) % count
}

// ChatPins holds the open chat's pinned messages, newest first, for the
// pinned bar under the header.
struct ChatPins {
mut:
	items   []MsgItem
	chat    int
	scope   int
	loaded  bool
	loading bool
	changed bool
	index   int
	hidden  bool
}

fn reset_chat_pins(mut a App) {
	a.chat_pins = ChatPins{
		scope: a.chat_pins.scope + 1
	}
}

// chat_pins_changed reloads the pinned bar on the next build, or once the
// fetch in flight finishes.
fn chat_pins_changed(mut a App) {
	if a.chat_pins.loading {
		a.chat_pins.changed = true
	} else {
		a.chat_pins.loaded = false
	}
}

// has_new_pin reports whether pins holds a message missing from previous.
fn has_new_pin(previous []MsgItem, pins []MsgItem) bool {
	return pins.any(fn [previous] (pin MsgItem) bool {
		return !previous.any(it.id == pin.id)
	})
}

// load_chat_pins fetches the open chat's pins for the bar under the header.
fn load_chat_pins(mut a App) {
	if a.screen != .chat || a.chat.id <= 0 || a.chat.thread_id != 0 {
		return
	}
	if a.chat_pins.chat != a.chat.id {
		reset_chat_pins(mut a)
		a.chat_pins.chat = a.chat.id
	}
	if a.chat_pins.loaded || a.chat_pins.loading {
		return
	}
	a.chat_pins.loading = true
	a.chat_pins.changed = false
	gen := a.session_gen
	scope := a.chat_pins.scope
	chat_id := a.chat.id
	c := a.crypto()
	spawn fn [gen, scope, chat_id, c] () {
		mut cr := c
		mut pins := []MsgItem{}
		mut loaded := false
		if raw := c.api.get[[]ApiMsg]('/chats/${chat_id}/pins') {
			mut tried := map[string]bool{}
			for pin in raw {
				pins << cr.decrypt_item(pin, mut tried)
			}
			loaded = true
		}
		post(gen, fn [scope, chat_id, pins, loaded] (mut a App) {
			// Only the chat's identity matters: the chat may be covered by
			// another screen, such as the music library, while this loads.
			if a.chat_pins.scope != scope || a.chat_pins.chat != chat_id {
				return
			}
			a.chat_pins.loading = false
			a.chat_pins.loaded = true
			if loaded {
				newest := newest_pins(pins)
				if has_new_pin(a.chat_pins.items, newest) {
					// A newly pinned message brings the bar back.
					a.chat_pins.hidden = false
				}
				a.chat_pins.items = newest
				if a.chat_pins.index >= a.chat_pins.items.len {
					a.chat_pins.index = 0
				}
			}
			if a.chat_pins.changed {
				a.chat_pins.changed = false
				a.chat_pins.loaded = false
				load_chat_pins(mut a)
			}
		})
	}()
}

fn open_pinned_messages(mut a App) {
	if a.screen != .chat || a.chat.id <= 0 || a.chat.thread_id != 0 {
		return
	}
	stop_voice_playback(mut a)
	volt_dismiss_keyboard()
	reset_history_search(mut a)
	a.history_search.open = true
	a.history_search.pins = true
	load_pinned_messages(mut a)
}

fn load_pinned_messages(mut a App) {
	if !a.history_search.pins {
		return
	}
	if a.history_search.loading {
		a.history_search.pins_changed = true
		return
	}
	a.history_search.loading = true
	a.history_search.error = ''
	a.history_search.pins_changed = false
	gen := a.session_gen
	scope := a.history_search.scope
	chat_id := a.chat.id
	c := a.crypto()
	spawn fn [gen, scope, chat_id, c] () {
		mut cr := c
		mut messages := []MsgItem{}
		mut failure := ''
		if pins := c.api.get[[]ApiMsg]('/chats/${chat_id}/pins') {
			mut tried := map[string]bool{}
			for pin in pins {
				messages << cr.decrypt_item(pin, mut tried)
			}
		} else {
			failure = 'Could not load pinned messages'
		}
		post(gen, fn [scope, chat_id, messages, failure] (mut a App) {
			if !history_search_matches(a, chat_id, scope) {
				return
			}
			a.history_search.loading = false
			if a.history_search.pins_changed {
				load_pinned_messages(mut a)
				return
			}
			a.history_search.error = failure
			a.history_search.results = messages
		})
	}()
}
