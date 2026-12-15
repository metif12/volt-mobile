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

// load_chat_pins fetches the open chat's pins for the bar under the header.
fn load_chat_pins(mut a App) {
	if a.screen != .chat || a.chat.id <= 0 || a.chat.thread_id != 0 {
		return
	}
	if a.chat_pins_chat != a.chat.id {
		a.chat_pins_chat = a.chat.id
		a.chat_pins = []
		a.chat_pins_loaded = false
		a.chat_pins_loading = false
		a.pin_index = 0
		a.pins_hidden = false
	}
	if a.chat_pins_loaded || a.chat_pins_loading {
		return
	}
	a.chat_pins_loading = true
	gen := a.session_gen
	chat_id := a.chat.id
	c := a.crypto()
	spawn fn [gen, chat_id, c] () {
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
		post(gen, fn [chat_id, pins, loaded] (mut a App) {
			if a.screen != .chat || a.chat.id != chat_id || a.chat_pins_chat != chat_id {
				return
			}
			a.chat_pins_loading = false
			a.chat_pins_loaded = true
			if !loaded {
				return
			}
			previous := if a.chat_pins.len > 0 { a.chat_pins[0].id } else { 0 }
			a.chat_pins = newest_pins(pins)
			if a.chat_pins.len > 0 && a.chat_pins[0].id != previous {
				// A newly pinned message brings the bar back.
				a.pins_hidden = false
			}
			if a.pin_index >= a.chat_pins.len {
				a.pin_index = 0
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
