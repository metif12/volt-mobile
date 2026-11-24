module main

import ui2

struct ApiThreadPage {
	root        ApiMsg
	messages    []ApiMsg
	next_before int
}

struct ApiThreadList {
	threads     []ApiMsg
	next_before int
}

struct TranscriptPage {
	root     MsgItem
	messages []MsgItem
	has_more bool
}

fn (mut c Crypto) fetch_transcript(chat ChatItem, before int) !TranscriptPage {
	if chat.thread_id == 0 {
		items := c.fetch(chat.id, before)!
		return TranscriptPage{ messages: items, has_more: items.len >= 100 }
	}
	query := message_page_query(before, c.is_admin)
	page := c.api.get[ApiThreadPage]('/chats/${chat.id}/threads/${chat.thread_id}${query}')!
	mut tried := map[string]bool{}
	mut messages := []MsgItem{cap: page.messages.len}
	root := c.decrypt_item(page.root, mut tried)
	for msg in page.messages {
		messages << c.decrypt_item(msg, mut tried)
	}
	return TranscriptPage{ root: root, messages: messages, has_more: page.next_before > 0 }
}

fn update_thread_root(mut a App, root MsgItem) {
	if root.id > 0 && root.id == a.chat.thread_id && root.revision >= a.thread_root.revision {
		if root.is_deleted {
			close_message_edit(mut a)
		}
		a.thread_root = root
		a.reply_sources[root.id] = root
	}
}

fn thread_can_send(a &App) bool {
	return a.chat.thread_id == 0 || (a.thread_root.id > 0 && !a.thread_root.is_deleted)
}

fn open_thread(mut a App, id int) {
	if a.screen != .chat || a.chat.thread_id > 0 || id <= 0 {
		return
	}
	a.parent_chat_draft = if a.thread_browser.open { a.thread_browser.draft } else { volt_text('composer') }
	open_chat_scope(mut a, ChatItem{ ...a.chat, thread_id: id })
}

fn leave_thread(mut a App) {
	draft := a.parent_chat_draft
	open_chat(mut a, ChatItem{ ...a.chat, thread_id: 0 })
	restore_parent_chat_draft(mut a, draft)
}

fn restore_parent_chat_draft(mut a App, draft string) {
	$if android {
		a.composer_seed = draft
	} $else {
		volt_set_text('composer', draft)
	}
}

fn thread_action_width(msg MsgItem) f64 {
	return if msg.thread_reply_count > 0 { 36.0 } else { 0.0 }
}

fn thread_message_action(msg MsgItem, x f64, y f64) ui2.Element {
	count := msg.thread_reply_count.str()
	name := tr('Thread replies: {count}').replace('{count}', count)
	return ui2.Element{
		...ui2.button('thread:${msg.id}', if msg.thread_reply_count > 99 { '99+' } else { count },
			ui2.rect(x, y, thread_action_width(msg), 36), ui2.BoxStyle{ transparent: true, radius: 8 },
			centered(c_accent, 13, true))
		accessibility_label: name
	}
}

struct ThreadBrowser {
mut:
	draft   string
	open    bool
	loading bool
	failed  bool
	before  int
	roots   []MsgItem
}

fn open_thread_browser(mut a App) {
	if a.screen != .chat || a.chat.thread_id > 0 {
		return
	}
	volt_dismiss_keyboard()
	a.thread_browser = ThreadBrowser{ open: true, draft: volt_text('composer') }
	a.thread_browser_generation++
	load_thread_list(mut a)
}

fn return_from_thread_browser(mut a App) {
	draft := a.thread_browser.draft
	close_thread_browser(mut a)
	restore_parent_chat_draft(mut a, draft)
}

fn close_thread_browser(mut a App) {
	a.thread_browser = ThreadBrowser{}
	a.thread_browser_generation++
}

fn load_thread_list(mut a App) {
	if !a.thread_browser.open || a.thread_browser.loading {
		return
	}
	a.thread_browser.loading = true
	a.thread_browser.failed = false
	gen := a.session_gen
	scope := a.thread_browser_generation
	chat_id := a.chat.id
	before := a.thread_browser.before
	c := a.crypto()
	spawn fn [gen, scope, chat_id, before, c] () {
		mut cr := c
		query := message_page_query(before, cr.is_admin)
		page := cr.api.get[ApiThreadList]('/chats/${chat_id}/threads${query}') or {
			post(gen, fn [scope] (mut a App) {
				if a.thread_browser_generation == scope {
					a.thread_browser.loading = false
					a.thread_browser.failed = true
				}
			})
			return
		}
		mut tried := map[string]bool{}
		roots := page.threads.map(cr.decrypt_item(it, mut tried))
		next := page.next_before
		post(gen, fn [scope, roots, next] (mut a App) {
			if a.thread_browser_generation == scope {
				a.thread_browser.roots << roots
				a.thread_browser.before = next
				a.thread_browser.loading = false
			}
		})
	}()
}

fn thread_browser_view(a &App, b ui2.Rect, top f64) []ui2.Element {
	y := top + header_h
	width := b.width - 2 * pad
	mut rows := []ui2.Element{}
	mut row_y := 10.0
	for root in a.thread_browser.roots {
		show_deleted := a.is_admin && root.is_deleted
		author, preview := if show_deleted {
			tr('Message deleted'), deleted_message_preview(a.chat, root)
		} else {
			reply_preview(a.chat, root)
		}
		count := tr('Thread replies: {count}').replace('{count}', root.thread_reply_count.str())
		row_box := if show_deleted { deleted_message_box() } else { box(c_panel, 8) }
		rows << ui2.button_view('thread:${root.id}', ui2.rect(pad, row_y, width, 64), row_box, [
			label('${author} · ${preview}', ui2.rect(12, 10, width - 24, 25), style(c_text, 14, true)),
			label(count, ui2.rect(12, 36, width - 24, 18), style(c_dim, 12, false)),
		])
		row_y += 72
	}
	if a.thread_browser.loading {
		rows << empty_note(tr('Loading…'), row_y, b.width)
	} else if a.thread_browser.failed {
		rows << secondary_button('threads_older', tr('Retry'), ui2.rect(pad, row_y, width, 40), true)
		rows << empty_note(tr('Could not load threads'), row_y + 46, b.width)
	} else if a.thread_browser.before > 0 {
		rows << secondary_button('threads_older', tr('Load earlier messages'), ui2.rect(pad, row_y, width, 40), true)
	} else if rows.len == 0 {
		rows << empty_note(tr('No threads yet'), row_y, b.width)
	}
	return [
		page_header(b.width, top, tr('Threads'), '', true, false, false, false, false),
		ui2.scroll('threads:${a.chat.id}', ui2.rect(0, y, b.width, b.height - y - a.bottom_inset), c_bg, rows),
	]
}

fn apply_thread_clear(mut a App, boundary ApiThreadClearBoundary) {
	if a.screen != .chat || a.chat.id != boundary.chat_id {
		return
	}
	if a.thread_browser.open {
		return_from_thread_browser(mut a)
	}
	if a.history_search.pins {
		close_history_search(mut a)
	}
	if a.message_edit.message.id > 0 && a.message_edit.message.id <= boundary.cleared_id {
		close_message_edit(mut a)
	}
	if a.message_delete.message.id > 0 && a.message_delete.message.id <= boundary.cleared_id {
		a.message_delete = MessageDelete{}
	}
	if a.chat.thread_id > 0 && a.chat.thread_id <= boundary.cleared_id {
		leave_thread(mut a)
	}
}
