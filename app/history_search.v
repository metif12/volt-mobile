// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math
import ui

const search_field = 'chat_search_query'
const search_row_h = 68.0

struct HistorySearch {
mut:
	open       bool
	pins       bool
	pins_changed bool
	scope      int
	query      string
	before     int
	cleared_id int
	loading    bool
	error      string
	results    []MsgItem
	updates    map[int]MsgItem
}

struct HistorySearchBatch {
mut:
	before     int
	cleared_id int
	results    []MsgItem
}

fn reset_history_search(mut a App) {
	a.history_search = HistorySearch{ scope: a.history_search.scope + 1 }
}

fn open_history_search(mut a App) {
	if a.screen != .chat || a.chat.id <= 0 {
		return
	}
	stop_voice_playback(mut a)
	reset_history_search(mut a)
	a.history_search.open = true
	volt_focus(search_field)
}

fn close_history_search(mut a App) {
	volt_dismiss_keyboard()
	reset_history_search(mut a)
}

fn start_history_search(mut a App) {
	query := volt_text(search_field).trim_space()
	reset_history_search(mut a)
	a.history_search.open = true
	a.history_search.query = query
	if query != '' {
		volt_dismiss_keyboard()
		load_history_search(mut a)
	}
}

fn history_search_matches(a &App, chat_id int, scope int) bool {
	return a.screen == .chat && a.chat.id == chat_id && a.history_search.open
		&& a.history_search.scope == scope
}

fn load_history_search(mut a App) {
	if a.history_search.loading || a.history_search.query == '' {
		return
	}
	a.history_search.loading = true
	a.history_search.error = ''
	gen := a.session_gen
	scope := a.history_search.scope
	chat := a.chat
	chat_id := chat.id
	before := a.history_search.before
	cleared_id := a.history_search.cleared_id
	query := a.history_search.query.to_lower()
	c := a.crypto()
	spawn fn [gen, scope, chat, chat_id, before, cleared_id, query, c] () {
		mut crypto := c
		batch := crypto.search_history(chat, before, cleared_id, query) or {
			message := err.msg()
			post(gen, fn [scope, chat_id, message] (mut a App) {
				if history_search_matches(a, chat_id, scope) {
					a.history_search.loading = false
					a.history_search.results.clear()
					a.history_search.error = message
				}
			})
			return
		}
		post(gen, fn [scope, chat_id, batch] (mut a App) {
			if history_search_matches(a, chat_id, scope) {
				apply_history_search_batch(mut a, batch)
				if batch.before > 0 {
					load_history_search(mut a)
				}
			}
		})
	}()
}

fn (mut c Crypto) search_history(chat ChatItem, before int, cleared_id int, query string) !HistorySearchBatch {
	chat_id := chat.id
	mut batch := HistorySearchBatch{ before: before, cleared_id: cleared_id }
	mut tried := map[string]bool{}
	for _ in 0 .. 10 {
		page := c.api.chat_history(chat_id, batch.before) or {
			return error('Could not search chat history.')
		}
		if !valid_search_page(page, chat_id, batch.before) {
			return error('Could not read the history page.')
		}
		if batch.before > 0 && page.cleared_id != batch.cleared_id {
			return error('Chat history changed. Search again.')
		}
		for raw in page.messages {
			text := c.message_plaintext(raw, mut tried) or {
				return error('A conversation key is unavailable.')
			}
			message := msg_item(raw, text)
			if search_matches_message(chat, message, query) {
				batch.results << message
			}
		}
		batch.cleared_id = page.cleared_id
		batch.before = page.next_before
		if batch.before == 0 || batch.results.len >= 50 {
			break
		}
	}
	return batch
}

fn valid_search_page(page ApiChatHistory, chat_id int, before int) bool {
	mut previous := before
	for msg in page.messages {
		if msg.chat_id != chat_id || msg.id <= page.cleared_id || (previous > 0 && msg.id >= previous) {
			return false
		}
		previous = msg.id
	}
	return page.next_before == 0 || (page.messages.len > 0 && page.next_before == previous)
}

fn search_result_text(message MsgItem, language InterfaceLanguage) string {
	return media_message_body(display_message_text(message, language)).fields().join(' ')
}

fn search_matches_message(chat ChatItem, message MsgItem, query string) bool {
	return !message.is_deleted && (chat.message_name(message).to_lower().contains(query)
		|| message.user.to_lower().contains(query)
		|| search_result_text(message, .english).to_lower().contains(query))
}

fn apply_history_search_batch(mut a App, batch HistorySearchBatch) {
	query := a.history_search.query.to_lower()
	for message in batch.results {
		// Changes already delivered over the socket take precedence.
		current := a.history_search.updates[message.id]
		result := if current.id > 0 && current.revision >= message.revision {
			current
		} else {
			message
		}
		if search_matches_message(a.chat, result, query) {
			a.history_search.results << result
		}
	}
	a.history_search.loading = false
	a.history_search.before = batch.before
	a.history_search.cleared_id = batch.cleared_id
}

fn update_search_message(mut a App, message MsgItem) {
	if !a.history_search.open {
		return
	}
	if a.history_search.pins {
		if message.pinned_at > 0 || a.history_search.loading
			|| a.history_search.results.any(it.id == message.id) {
			load_pinned_messages(mut a)
		}
		return
	}
	if a.history_search.query == '' {
		return
	}
	previous := a.history_search.updates[message.id]
	if previous.is_deleted || previous.revision > message.revision {
		return
	}
	a.history_search.updates[message.id] = message
	for i, result in a.history_search.results {
		if result.id != message.id || result.revision > message.revision {
			continue
		}
		if search_matches_message(a.chat, message, a.history_search.query.to_lower()) {
			a.history_search.results[i] = message
		} else {
			a.history_search.results.delete(i)
		}
		return
	}
}

fn history_search_status(search &HistorySearch) string {
	if search.loading {
		return if search.pins { tr('Loading…') } else { tr('Searching…') }
	}
	if search.error != '' {
		return error_text(search.error)
	}
	if search.pins {
		return if search.results.len == 0 { tr('No pinned messages') } else { '' }
	}
	if search.query == '' {
		return ''
	}
	return search_match_count(search.results.len, app().active_language)
}

fn history_search_view(a &App, b ui.Rect, top f64) ui.Element {
	field_y := top + header_h + 4
	search := a.history_search
	list_y := field_y + if search.pins { 0.0 } else { 54.0 }
	w := b.width - 2 * pad
	list_h := math.max(0.0, b.height - list_y - a.bottom_inset)
	scroll_id := 'search_results_${search.scope}'
	status := history_search_status(&search)
	status_h := if status != '' { 28.0 } else { 0.0 }
	mut results := []ui.Element{}
	if status != '' {
		results << label(status, ui.rect(pad, 0, w, status_h), style(if search.error == '' {
			theme().dim
		} else {
			theme().danger
		}, 13, false))
	}
	end_y := status_h + search_row_h * f64(search.results.len)
	mut first := 0
	mut end := search.results.len
	$if android || (macos && ui_custom_rendering ?) {
		if end > 0 {
			layout := ui.virtual_list_fixed(end, search_row_h, 0) or { panic(err) }
			range := layout.range(list_h, volt_scroll_offset(scroll_id) - status_h, 4)
			first, end = range.start, range.end
			results << scroll_extent(end_y)
		}
	}
	for i in first .. end {
		message := search.results[i]
		y := status_h + search_row_h * f64(i)
		results << ui.button_view('search_jump:${message.id}', ui.rect(pad, y, w,
			search_row_h - 6), box(theme().panel, 9), [
			label('${a.chat.message_name(message)} · ${clock_time(message.time)}', ui.rect(12, 7,
				w - 24, 20), style(theme().accent_text, 12, true)),
			label(search_result_text(message, a.active_language), ui.rect(12, 28, w - 24, 24),
				style(theme().text, 14, false)),
		])
	}
	if search.pins && search.error != '' {
		results << secondary_button('retry_pins', tr('Retry'), ui.rect(pad, end_y + 4,
			w, 44), true)
	}
	title := if search.pins { tr('Pinned messages') } else { tr('Search messages') }
	mut children := [
		page_header(b.width, top, title, '', true, false, false, false, false),
		ui.scroll(scroll_id, ui.rect(0, list_y, b.width, list_h), theme().bg, results),
	]
	if !search.pins {
		children << ui.text_field_with_submit(search_field, 'search_submit', tr('Search this conversation'), search.query,
			ui.rect(pad, field_y, w - 82, 44), field_box(), style(theme().text, 15, false),
			ui.keyboard_default)
		children << primary_button('search_submit', tr('Search'), ui.rect(b.width - pad - 74, field_y, 74, 44),
			true)
	}
	return ui.view('history_search', b, box(theme().bg, 0), children)
}
