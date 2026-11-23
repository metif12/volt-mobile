module main

import math
import ui2
import x.json2

struct ChatMedia {
mut:
	scope        int
	open         bool
	loading      bool
	more         bool
	before       int
	cleared_id   int
	locked       bool
	error        string
	items        []MsgItem
	updates      map[int]MsgItem
	jump_id      int
	scroll_id    int
	highlight_id int
	viewport_h   f64
}

struct MediaBatch {
mut:
	items      []MsgItem
	before     int
	cleared_id int
	locked     bool
}

struct ForwardedImage {
	sender string
	text   string
}

fn media_message_body(text string) string {
	prefix := 'volt:forward:v1:'
	if !text.starts_with(prefix) {
		return text
	}
	forward := json2.decode[ForwardedImage](text[prefix.len..]) or { return '' }
	if forward.sender == '' {
		return ''
	}
	return forward.text
}

fn forwarded_image_file(text string) FileInfo {
	if !text.starts_with('volt:forward:v1:') {
		return FileInfo{}
	}
	file := parse_file_message(media_message_body(text)) or { return FileInfo{} }
	return if file.shows_inline() { file } else { FileInfo{} }
}

fn is_media_message(msg MsgItem) bool {
	if msg.is_deleted || msg.id <= 0 {
		return false
	}
	if msg.file.shows_inline() {
		return true
	}
	link := media_message_body(msg.text).trim_space().trim('<>')
	if !link.starts_with('https://') || link.fields().len != 1 {
		return false
	}
	path := link.all_before('?').all_before('#').to_lower()
	return path.ends_with('.png') || path.ends_with('.jpg') || path.ends_with('.jpeg')
		|| path.ends_with('.webp') || path.ends_with('.gif')
}

fn reset_chat_media(mut a App) {
	a.media = ChatMedia{ scope: a.media.scope + 1 }
}

fn open_chat_media(mut a App) {
	if a.screen != .chat || a.chat.id <= 0 || a.media.open {
		return
	}
	reset_chat_media(mut a)
	a.media.open = true
	a.media.more = true
	volt_dismiss_keyboard()
	load_chat_media(mut a)
}

fn (mut c Crypto) fetch_chat_media(chat_id int, before int, cleared_id int) !MediaBatch {
	mut batch := MediaBatch{ before: before, cleared_id: cleared_id }
	mut tried := map[string]bool{}
	for _ in 0 .. 10 {
		page := c.api.chat_history(chat_id, batch.before)!
		if batch.before > 0 && page.cleared_id != batch.cleared_id {
			return MediaBatch{ cleared_id: page.cleared_id }
		}
		if page.next_before > 0 && (page.messages.len == 0
			|| page.next_before != page.messages.last().id
			|| (batch.before > 0 && page.next_before >= batch.before)) {
			return error('invalid media cursor')
		}
		batch.cleared_id = page.cleared_id
		for raw in page.messages {
			if raw.chat_id != chat_id || raw.id <= page.cleared_id {
				return error('invalid media history')
			}
			text := if is_encrypted_text(raw.text) {
				key := c.chat_key(chat_id, message_epoch(raw.text), mut tried) or {
					batch.locked = true
					continue
				}
				decrypt_message(raw.text, key) or {
					batch.locked = true
					continue
				}
			} else {
				raw.text.replace('&lt;', '<').replace('&gt;', '>').replace('&amp;', '&')
			}
			msg := msg_item(raw, text)
			if is_media_message(msg) {
				batch.items << msg
			}
		}
		batch.before = page.next_before
		if batch.before == 0 || batch.items.len >= 24 {
			break
		}
	}
	return batch
}

fn media_matches(a &App, chat_id int, scope int) bool {
	return a.screen == .chat && a.chat.id == chat_id && a.media.scope == scope
}

fn load_chat_media(mut a App) {
	if !a.media.open || a.media.loading || !a.media.more {
		return
	}
	a.media.loading = true
	a.media.error = ''
	gen := a.session_gen
	scope := a.media.scope
	chat_id := a.chat.id
	before := a.media.before
	cleared_id := a.media.cleared_id
	c := a.crypto()
	spawn fn [gen, scope, chat_id, before, cleared_id, c] () {
		mut cr := c
		batch := cr.fetch_chat_media(chat_id, before, cleared_id) or {
			post(gen, fn [scope, chat_id] (mut a App) {
				if media_matches(a, chat_id, scope) {
					a.media.loading = false
					a.media.error = 'Could not load images.'
				}
			})
			return
		}
		post(gen, fn [scope, chat_id, batch] (mut a App) {
			if media_matches(a, chat_id, scope) {
				apply_media_batch(mut a, batch)
			}
		})
	}()
}

fn apply_media_batch(mut a App, batch MediaBatch) {
	if batch.cleared_id != a.media.cleared_id {
		a.media.items = a.media.items.filter(it.id > batch.cleared_id)
	}
	for msg in batch.items {
		recent := a.media.updates[msg.id]
		current := if recent.id > 0 && recent.revision >= msg.revision { recent } else { msg }
		if is_media_message(current) && !a.media.items.any(it.id == current.id) {
			a.media.items << current
		}
	}
	a.media.items.sort(a.id > b.id)
	a.media.cleared_id = batch.cleared_id
	a.media.before = batch.before
	a.media.more = batch.before > 0
	a.media.loading = false
	a.media.locked = a.media.locked || batch.locked
}

fn update_media_message(mut a App, msg MsgItem) {
	if msg.is_deleted && msg.id == a.media.highlight_id {
		a.media.highlight_id = 0
	}
	if !a.media.open || msg.id <= a.media.cleared_id {
		return
	}
	if previous := a.media.updates[msg.id] {
		if previous.is_deleted || previous.revision > msg.revision {
			return
		}
	}
	a.media.updates[msg.id] = msg
	for i, item in a.media.items {
		if item.id == msg.id && item.revision <= msg.revision {
			if is_media_message(msg) {
				a.media.items[i] = msg
			} else {
				a.media.items.delete(i)
			}
			return
		}
	}
}

// Fetch complete pages between the current transcript and the selection. This
// keeps the transcript continuous when scrolling back toward newer messages.
struct MediaJump {
mut:
	items []MsgItem
	more  bool
}

fn (mut c Crypto) fetch_media_jump(chat ChatItem, before int, target int) !MediaJump {
	mut cursor := before
	mut result := MediaJump{}
	for cursor == 0 || cursor > target {
		page := c.fetch_transcript(chat, cursor)!
		result.items << page.messages
		result.more = page.has_more
		if !result.more {
			break
		}
		next := page.messages[0].id
		if next <= 0 || (cursor > 0 && next >= cursor) {
			return error('invalid message cursor')
		}
		cursor = next
	}
	return result
}

fn jump_from_media(mut a App, id int) {
	if !a.media.open || !a.media.items.any(it.id == id) {
		return
	}
	jump_to_chat_message(mut a, id)
}

fn jump_to_chat_message(mut a App, id int) {
	if a.screen != .chat || id <= 0 {
		return
	}
	reset_chat_media(mut a)
	a.status = ''
	if select_media_message(mut a, id) {
		return
	}
	if a.reply_sources[id].is_deleted {
		a.status = 'Message unavailable.'
		return
	}
	before := if a.msgs.len > 0 { a.msgs[0].id } else { 0 }
	a.media.jump_id = id
	gen := a.session_gen
	scope := a.media.scope
	chat := a.chat
	c := a.crypto()
	spawn fn [gen, scope, chat, before, id, c] () {
		chat_id := chat.id
		mut cr := c
		jump := cr.fetch_media_jump(chat, before, id) or {
			post(gen, fn [scope, chat_id] (mut a App) {
				if media_matches(a, chat_id, scope) {
					a.media.jump_id = 0
					a.status = 'Could not open the message.'
				}
			})
			return
		}
		post(gen, fn [scope, chat_id, id, jump] (mut a App) {
			if !media_matches(a, chat_id, scope) {
				return
			}
			a.media.jump_id = 0
			if !select_media_message(mut a, id) {
				if jump.items.any(it.id == id) && !a.reply_sources[id].is_deleted {
					a.has_more = jump.more
					merge_history(mut a, jump.items)
				}
				if !select_media_message(mut a, id) {
					a.status = 'Message unavailable.'
				}
			}
		})
	}()
}

fn select_media_message(mut a App, id int) bool {
	i := message_index(a.msgs, id)
	if i == a.msgs.len || a.msgs[i].id != id {
		return false
	}
	a.media.highlight_id = id
	a.media.scroll_id = id
	a.scroll_bottom = 0
	a.keep_offset = 0
	return true
}

fn media_gallery(mut a App, b ui2.Rect, top f64) ui2.Element {
	header := page_header(b.width, top, tr('Media'), '', true, false, false, false, false)
	y := top + header_h
	height := math.max(0, b.height - y - a.bottom_inset)
	id := 'media_scroll_${a.media.scope}'
	gap := 8.0
	columns := int(math.clamp(math.floor((b.width - 2 * pad + gap) / 105), 2, 5))
	size := math.max(1.0, (b.width - 2 * pad - (columns - 1) * gap) / columns)
	stride := size + gap
	rows := (a.media.items.len + columns - 1) / columns
	notes_y := pad + rows * stride
	mut children := []ui2.Element{}
	mut first_item := 0
	mut end := a.media.items.len
	$if android || (macos && ui2_custom_rendering ?) {
		scroll := volt_scroll_offset(id)
		first_item = math.max(0, int((scroll - pad) / stride) - 1) * columns
		end = math.min(end, (int((scroll + height) / stride) + 2) * columns)
	}
	for i in first_item .. end {
		msg := a.media.items[i]
		children << media_tile(mut a, msg, ui2.rect(pad + (i % columns) * stride,
			pad + (i / columns) * stride, size, size))
	}
	note := if a.media.error != '' {
		error_text(a.media.error)
	} else if a.media.loading {
		tr('Loading images…')
	} else if a.media.locked {
		tr('Some messages could not be decrypted.')
	} else if a.media.items.len == 0 {
		if a.media.more {
			tr('No images found in this part of the chat.')
		} else {
			tr('No images in this chat.')
		}
	} else {
		''
	}
	mut next_y := notes_y
	if note != '' {
		children << empty_note(note, next_y, b.width)
		next_y += 32
	}
	if a.media.more && !a.media.loading {
		children << link_button('media_older', if a.media.error == '' {
			tr('Load older images')
		} else {
			tr('Try again')
		}, ui2.rect(pad, next_y, b.width - 2 * pad, 44), c_accent)
		next_y += 44
	}
	children << scroll_extent(next_y + pad)
	return ui2.view('media_gallery', b, box(c_bg, 0), [
		header,
		ui2.scroll(id, ui2.rect(0, y, b.width, height), c_bg, children),
	])
}

fn media_tile(mut a App, msg MsgItem, frame ui2.Rect) ui2.Element {
	mut children := []ui2.Element{}
	mut note := tr('Image link')
	mut name := note
	if msg.file.shows_inline() {
		name = if msg.file.name != '' { msg.file.name } else { tr('Image') }
		if msg.file.blurred {
			note = tr('Blurred image')
		} else {
			// Keep previews separate from showing the original in the transcript.
			st := image_state(mut a, msg.chat_id, msg.file)
			if st.status == .ready {
				children << ui2.image('', st.path, ui2.rect(0, 0, frame.width, frame.height))
			}
			note = match st.status {
				.loading { tr('Loading image…') }
				.removed { tr('Image no longer available') }
				.failed { tr('Preview unavailable') }
				.ready { '' }
			}
		}
	}
	if note != '' {
		children << label(note, ui2.rect(6, 0, frame.width - 12, frame.height), ui2.TextStyle{
			color:  c_dim
			size:   13
			align:  .center
			valign: .middle
			lines:  3
		})
	}
	return ui2.Element{
		...ui2.button_view('media_jump:${msg.id}', frame, bordered_box(c_input, 8, c_line), children)
		accessibility_label: tr('Show {name} from {author} in chat').replace_each([
			'{name}',
			name,
			'{author}',
			a.chat.message_name(msg),
		])
	}
}
