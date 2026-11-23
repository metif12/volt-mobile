module main

import math
import time
import ui2

// Colors of volt.im's dark theme.
const c_bg = u32(0x313338)
const c_panel = u32(0x2b2d31)
const c_nav = u32(0x1e1f22)
const c_input = u32(0x383a40)
const c_text = u32(0xececec)
const c_dim = u32(0x949ba4)
const c_accent = u32(0x05a7fc)
const c_danger = u32(0xf23f42)
const c_online = u32(0x23a55a)
const c_line = u32(0x3f4147)
const c_outgoing = u32(0x304558)

const header_h = 52.0
const tabs_h = 44.0
const row_h = 64.0
const composer_button_h = 40.0
const composer_pad = 8.0
const pad = 16.0
const line_h = 20.0
const text_size = 15.0
const older_h = 48.0

const username_colors = [u32(0x368ad1), 0x3fa91f, 0xff8700, 0x8e6bff, 0xd600ff, 0xff009f, 0xc7518b]

fn style(color u32, size f64, bold bool) ui2.TextStyle {
	return ui2.TextStyle{
		color: color
		size:  size
		bold:  bold
	}
}

fn centered(color u32, size f64, bold bool) ui2.TextStyle {
	return ui2.TextStyle{
		color: color
		size:  size
		bold:  bold
		align: .center
	}
}

fn label(text string, frame ui2.Rect, st ui2.TextStyle) ui2.Element {
	return ui2.label('', text, frame, st)
}

fn box(bg u32, radius f64) ui2.BoxStyle {
	return ui2.BoxStyle{
		bg:     bg
		radius: radius
	}
}

fn field_box() ui2.BoxStyle {
	return ui2.BoxStyle{
		bg:            c_input
		radius:        8
		border_color:  c_line
		border_left:   1
		border_top:    1
		border_right:  1
		border_bottom: 1
	}
}

fn primary_button(id string, title string, frame ui2.Rect, enabled bool) ui2.Element {
	return ui2.Element{
		...ui2.button(id, title, frame, box(if enabled { c_accent } else { c_input }, 8),
			centered(if enabled { u32(0xffffff) } else { c_dim }, 16, true))
		enabled: enabled
	}
}

fn link_button(id string, title string, frame ui2.Rect, color u32) ui2.Element {
	return ui2.button(id, title, frame, box(c_bg, 8), centered(color, 15, false))
}

fn username_color(user string) u32 {
	mut hash := u32(0)
	for c in user {
		hash = hash * 31 + u32(c)
	}
	return username_colors[hash % u32(username_colors.len)]
}

fn initial(name string) string {
	runes := name.trim_left('#@ ').runes()
	return if runes.len > 0 { runes[0].str().to_upper() } else { '?' }
}

fn relative_time(unix int) string {
	if unix <= 0 {
		return ''
	}
	diff := int(time.now().unix()) - unix
	return if diff < 60 {
		'now'
	} else if diff < 3600 {
		'${diff / 60}m'
	} else if diff < 86400 {
		'${diff / 3600}h'
	} else {
		'${diff / 86400}d'
	}
}

fn clock_time(unix i64) string {
	t := time.unix(unix).local()
	now := time.now()
	if t.year == now.year && t.month == now.month && t.day == now.day {
		return t.hhmm()
	}
	return '${t.custom_format('MMM D')} ${t.hhmm()}'
}

// header draws the top bar with an optional button on each side.
fn header(width f64, top f64, title string, left_id string, left_title string, right_id string, right_title string) ui2.Element {
	mut children := [
		label(title, ui2.rect(90, top + 14, width - 180, 24), centered(c_text, 17, true)),
	]
	if left_id != '' {
		children << ui2.button(left_id, left_title, ui2.rect(4, top + 6, 86, 40), box(c_nav,
			8), style(c_accent, 16, false))
	}
	if right_id != '' {
		children << ui2.button(right_id, right_title, ui2.rect(width - 94, top + 6, 90,
			40), box(c_nav, 8), centered(c_accent, 15, false))
	}
	return ui2.view('header', ui2.rect(0, 0, width, top + header_h), box(c_nav, 0), children)
}

// ── Login ─────────────────────────────────────────────────────────

fn login_screen(a &App, b ui2.Rect, top f64) []ui2.Element {
	w := if b.width - 2 * pad > 420 { 420.0 } else { b.width - 2 * pad }
	x := (b.width - w) / 2
	mut y := top + if b.height > 640 { b.height * 0.16 } else { 40.0 }
	mut out := []ui2.Element{}
	out << label('Volt', ui2.rect(x, y, w, 48), centered(c_accent, 40, true))
	y += 56
	out << label('Sign in to your account', ui2.rect(x, y, w, 22), centered(c_dim, 15, false))
	y += 44
	out << ui2.text_field_with_submit('login_user', 'login_next', 'Username', '', ui2.rect(x,
		y, w, 46), field_box(), style(c_text, 16, false), ui2.keyboard_default)
	y += 58
	out << ui2.with_secure_entry(ui2.text_field_with_submit('login_pass', 'login', 'Password',
		'', ui2.rect(x, y, w, 46), field_box(), style(c_text, 16, false), ui2.keyboard_default))
	y += 66
	out << primary_button('login', if a.busy { 'Signing in…' } else { 'Sign in' }, ui2.rect(x,
		y, w, 48), !a.busy)
	y += 64
	if a.status != '' {
		lines := volt_wrap_text_to_width(a.status, style(c_danger, 14, false), w)
		color := if a.busy { c_dim } else { c_danger }
		for line in lines {
			out << label(line, ui2.rect(x, y, w, 20), centered(color, 14, false))
			y += 20
		}
	}
	host := base_url.all_after('://')
	out << label('Server: ${host}', ui2.rect(x, b.height - bottom_inset() - 36, w, 18),
		centered(c_dim, 12, false))
	return out
}

fn unlock_screen(a &App, b ui2.Rect, top f64) []ui2.Element {
	w := if b.width - 2 * pad > 420 { 420.0 } else { b.width - 2 * pad }
	x := (b.width - w) / 2
	mut y := top + if b.height > 640 { b.height * 0.16 } else { 40.0 }
	mut out := []ui2.Element{}
	out << label('Unlock messages', ui2.rect(x, y, w, 30), centered(c_text, 24, true))
	y += 44
	for line in volt_wrap_text_to_width('Your account uses a separate encryption key. Enter it to read and send messages.',
		style(c_dim, 15, false), w) {
		out << label(line, ui2.rect(x, y, w, 20), centered(c_dim, 15, false))
		y += 20
	}
	y += 24
	out << ui2.with_secure_entry(ui2.text_field_with_submit('unlock_key', 'unlock', 'Encryption key',
		'', ui2.rect(x, y, w, 46), field_box(), style(c_text, 16, false), ui2.keyboard_default))
	y += 66
	out << primary_button('unlock', if a.busy { 'Unlocking…' } else { 'Unlock' }, ui2.rect(x,
		y, w, 48), !a.busy)
	y += 60
	out << link_button('logout', 'Sign out', ui2.rect(x, y, w, 40), c_dim)
	y += 52
	if a.status != '' {
		for line in volt_wrap_text_to_width(a.status, style(c_danger, 14, false), w) {
			out << label(line, ui2.rect(x, y, w, 20), centered(if a.busy { c_dim } else { c_danger },
				14, false))
			y += 20
		}
	}
	return out
}

// ── Home: conversations and servers ───────────────────────────────

fn avatar(name string, x f64, y f64, size f64, square bool) ui2.Element {
	return ui2.view('', ui2.rect(x, y, size, size), box(username_color(name), if square {
		12
	} else {
		size / 2
	}), [
		label(initial(name), ui2.rect(0, 0, size, size), ui2.TextStyle{
			color:  0xffffff
			size:   size * 0.45
			bold:   true
			align:  .center
			valign: .middle
		}),
	])
}

fn badge(count int, right f64, y f64) ui2.Element {
	text := if count > 99 { '99+' } else { count.str() }
	w := if text.len > 1 { 14.0 + 8 * text.len } else { 22.0 }
	return ui2.view('', ui2.rect(right - w, y, w, 22), box(c_danger, 11), [
		label(text, ui2.rect(0, 0, w, 22), ui2.TextStyle{
			color:  0xffffff
			size:   12
			bold:   true
			align:  .center
			valign: .middle
		}),
	])
}

fn list_row(id string, y f64, width f64, title string, subtitle string, subtitle_color u32, unread int, square bool, online bool) ui2.Element {
	mut children := [
		avatar(title, pad, 12, 40, square),
		label(title, ui2.rect(pad + 52, 12, width - pad - 52 - 60, 22), style(c_text, 16,
			unread > 0)),
		label(subtitle, ui2.rect(pad + 52, 35, width - pad - 52 - 60, 18), style(subtitle_color,
			13, false)),
		ui2.view('', ui2.rect(pad + 52, row_h - 1, width - pad - 52, 1), box(c_line, 0),
			[]),
	]
	if online {
		children << ui2.view('', ui2.rect(pad + 29, 41, 13, 13), ui2.BoxStyle{
			bg:            c_online
			radius:        6.5
			border_color:  c_bg
			border_left:   2
			border_top:    2
			border_right:  2
			border_bottom: 2
		}, [])
	}
	if unread > 0 {
		children << badge(unread, width - pad, 21)
	}
	return ui2.button_view(id, ui2.rect(0, y, width, row_h), box(c_bg, 0), children)
}

fn empty_note(text string, y f64, width f64) ui2.Element {
	return label(text, ui2.rect(pad, y, width - 2 * pad, 22), centered(c_dim, 15, false))
}

fn home_screen(a &App, b ui2.Rect, top f64) []ui2.Element {
	mut out := []ui2.Element{}
	out << header(b.width, top, 'Volt', '', '', 'settings', 'Settings')
	tabs_y := top + header_h
	half := (b.width - 2 * pad - 4) / 2
	out << ui2.view('tabs', ui2.rect(0, tabs_y, b.width, tabs_h), box(c_nav, 0), [
		ui2.button('tab:direct', 'Direct', ui2.rect(pad, 4, half, 34), box(if a.tab == .direct {
			c_input
		} else {
			c_nav
		}, 8), centered(if a.tab == .direct { c_text } else { c_dim }, 15, true)),
		ui2.button('tab:servers', 'Servers', ui2.rect(pad + half + 4, 4, half, 34), box(if a.tab == .servers {
			c_input
		} else {
			c_nav
		}, 8), centered(if a.tab == .servers { c_text } else { c_dim }, 15, true)),
	])
	list_y := tabs_y + tabs_h
	mut status_h := 0.0
	if a.status != '' && !a.busy {
		status_h = 52
	}
	list_h := b.height - list_y - a.bottom_inset - status_h
	id, count, row_y := if a.tab == .direct {
		'list_direct', a.dms.len, 0.0
	} else if a.server.id == 0 {
		'list_servers', a.servers.len, 0.0
	} else {
		'list_channels_${a.server.id}', a.channels.len, 48.0
	}
	mut rows := []ui2.Element{}
	mut first_row := 0
	mut end := count
	$if android || (macos && ui2_custom_rendering ?) {
		if count > 0 {
			layout := ui2.virtual_list_fixed(count, row_h, 0) or { panic(err) }
			range := layout.range(math.max(0.0, list_h), volt_scroll_offset(id) - row_y, 4)
			first_row, end = range.start, range.end
			rows << scroll_extent(row_y + range.total)
		}
	}
	if a.tab == .direct {
		for i in first_row .. end {
			chat := a.dms[i]
			subtitle := if chat.is_partner_online {
				'online'
			} else if chat.last_msg_time > 0 {
				'active ${relative_time(chat.last_msg_time)} ago'
			} else {
				''
			}
			rows << list_row('chat:${chat.id}', row_h * i, b.width, chat.name, subtitle, if chat.is_partner_online {
				c_online
			} else {
				c_dim
			}, chat.nr_unread, false, chat.is_partner_online)
		}
		if a.dms.len == 0 {
			rows << empty_note(if a.busy { 'Loading…' } else { 'No conversations yet' }, 32,
				b.width)
		}
	} else if a.server.id == 0 {
		for i in first_row .. end {
			server := a.servers[i]
			subtitle := if server.long_name != '' && server.long_name != server.name {
				server.long_name
			} else {
				'Server'
			}
			rows << list_row('server:${server.id}', row_h * i, b.width, server.name, subtitle, c_dim,
				server.nr_unread, true, false)
		}
		if a.servers.len == 0 {
			rows << empty_note(if a.busy { 'Loading…' } else { 'You have not joined any servers' },
				32, b.width)
		}
	} else {
		rows << ui2.button_view('servers_back', ui2.rect(0, 0, b.width, 48), box(c_panel, 0), [
			label('‹  All servers', ui2.rect(pad, 14, 120, 20), style(c_accent, 15, false)),
			label(a.server.name, ui2.rect(140, 14, b.width - 140 - pad, 20), ui2.TextStyle{
				color: c_text
				size:  15
				bold:  true
				align: .right
			}),
		])
		for i in first_row .. end {
			chat := a.channels[i]
			rows << list_row('channel:${chat.id}', row_y + row_h * i, b.width, '# ${chat.name}', if chat.nr_unread > 0 {
				'${chat.nr_unread} new'
			} else {
				''
			}, c_dim, chat.nr_unread, true, false)
		}
		if a.channels.len == 0 {
			rows << empty_note('Loading channels…', row_y + 24, b.width)
		}
	}
	out << ui2.scroll(id, ui2.rect(0, list_y, b.width, list_h), c_bg, rows)
	if status_h > 0 {
		sy := list_y + list_h
		out << ui2.view('status', ui2.rect(0, sy, b.width, status_h), box(c_panel, 0), [
			label(a.status, ui2.rect(pad, 8, b.width - 2 * pad - 90, 36), ui2.TextStyle{
				color: c_danger
				size:  13
				lines: 2
			}),
			ui2.button('retry', 'Retry', ui2.rect(b.width - pad - 80, 8, 80, 36), box(c_input,
				8), centered(c_text, 14, true)),
		])
	}
	return out
}

// ── Conversation ──────────────────────────────────────────────────

struct ImageViewer {
	path string
	size ui2.ImageSize
}

fn open_image(mut a App, key string) {
	st := a.images[key] or { return }
	if a.screen != .chat || st.status != .ready {
		return
	}
	volt_dismiss_keyboard()
	a.image_viewer = ImageViewer{
		path: st.path
		size: ui2.image_natural_size(st.path) or { ui2.ImageSize{} }
	}
}

fn image_viewer(image ImageViewer, b ui2.Rect, top f64) ui2.Element {
	frame := ui2.image_fit_rect(.contain, b.width, b.height, image.size.width, image.size.height,
		0.5, 0.5)
	return ui2.view('image_viewer', b, ui2.BoxStyle{ transparent: true }, [
		ui2.Element{
			...ui2.button('image_viewer_backdrop', '', ui2.rect(0, 0, b.width, b.height), box(0x000000,
				0), ui2.TextStyle{})
			accessibility_role: 'presentation'
		},
		ui2.image('full_image', image.path, frame),
		ui2.Element{
			...ui2.button('close_image', '×', ui2.rect(b.width - 56, top + 12, 44, 44), box(c_panel,
				22), centered(0xffffff, 26, false))
			accessibility_label: 'Close image'
		},
	])
}

fn send_image_dialog(b ui2.Rect, bottom f64) ui2.Element {
	width := math.min(300.0, b.width - 2 * pad)
	height := 206.0
	button_w := width - 24
	return ui2.view('send_image_dialog', b, ui2.BoxStyle{ transparent: true }, [
		ui2.Element{
			...ui2.button('cancel_image_backdrop', '', b, ui2.BoxStyle{ transparent: true },
				ui2.TextStyle{})
			accessibility_role: 'presentation'
		},
		ui2.view('send_image_options', ui2.rect((b.width - width) / 2,
			math.max(pad, (b.height - bottom - height) / 2), width, height), box(c_panel, 12), [
			label('Send image?', ui2.rect(12, 8, button_w, 36), centered(c_text, 17, true)),
			ui2.button('send_blurred_image', 'Send blurred', ui2.rect(12, 50, button_w, 44),
				box(c_input, 8), centered(c_accent, 15, true)),
			ui2.button('send_normal_image', 'Send image', ui2.rect(12, 100, button_w, 44),
				box(c_input, 8), centered(c_text, 15, true)),
			ui2.button('cancel_image', 'Cancel', ui2.rect(12, 150, button_w, 44),
				box(c_panel, 8), centered(c_dim, 15, false)),
		]),
	])
}

struct MsgRow {
	y             f64 // Where the body starts, below a group's name line.
	end           f64
	starts_group  bool
	right_aligned bool
	body_w        f64
	lines         []string
	image_w       f64 // An image message's box; 0 for text.
	image_h       f64
	reactions     []ui2.Rect
}

struct TranscriptLayout {
mut:
	width         f64
	exact         bool
	messages_left bool
	rows          []MsgRow
}

const msg_x = 64.0
// Room at the end of the user's own messages for the clock or checks.
const status_w = 26.0
const outgoing_pad = 8.0

fn transcript_width() f64 {
	return volt_bounds().width - msg_x - pad
}

fn same_group(prev MsgItem, m MsgItem) bool {
	return prev.user_id == m.user_id && prev.user == m.user && m.time - prev.time < 600
}

// Keep the unchanged prefix when messages are appended or confirmed.
fn (mut layout TranscriptLayout) invalidate_from(index int) {
	if index < layout.rows.len {
		layout.rows.trim(index)
	}
}

fn (mut layout TranscriptLayout) update(msgs []MsgItem, width f64, messages_left bool) f64 {
	exact := volt_text_measurement_exact()
	if width != layout.width || exact != layout.exact || messages_left != layout.messages_left {
		layout.rows.clear()
		layout.width = width
		layout.exact = exact
		layout.messages_left = messages_left
	}
	mut y := if layout.rows.len == 0 { 8.0 } else { layout.rows.last().end }
	for i in layout.rows.len .. msgs.len {
		m := msgs[i]
		starts_group := i == 0 || !same_group(msgs[i - 1], m)
		if starts_group && i > 0 {
			y += 14
		}
		y += if starts_group { 22.0 } else { 2.0 }
		body_width := if m.id > 0 { width - reply_action_w - reaction_action_w } else { width }
		own := m.state != .received
		right_aligned := own && !messages_left
		quote_space := if m.reply_to_id > 0 { reply_quote_h + reply_gap } else { 0.0 }
		reactions := reaction_frames(m.reactions, width, right_aligned)
		reaction_space := if reactions.len > 0 { reactions.last().y + reaction_chip_h } else { 0.0 }
		if m.file.shows_inline() {
			image_width := if right_aligned { body_width - status_w } else { width }
			mut w, mut h := image_display_size(m.file.width, m.file.height, image_width)
			if m.file.blurred {
				w = math.max(w, math.min(image_width, 122.0))
				h = math.max(h, 44.0)
			}
			end := y + h + 4 + quote_space + reaction_space
			layout.rows << MsgRow{
				y:             y
				end:           end
				starts_group:  starts_group
				right_aligned: right_aligned
				body_w:        if right_aligned { w + status_w } else { body_width }
				image_w:       w
				image_h:       h
				reactions:     reactions
			}
			y = end
			continue
		}
		horizontal_padding := if right_aligned { 2 * outgoing_pad } else { 0.0 }
		non_text_width := horizontal_padding + if own { status_w } else { 0.0 }
		text_style := message_text_style(m, c_text)
		lines := volt_wrap_text_to_width(m.text, text_style, body_width - non_text_width)
		mut fitted_width := body_width
		if right_aligned {
			mut line_width := 0.0
			for line in lines {
				line_width = math.max(line_width, volt_measure_text_width(line, text_style))
			}
			fitted_width = math.min(body_width, math.ceil(line_width) + non_text_width + 2)
		}
		body_line_h := if m.reply_to_id > 0 { reply_line_h } else { line_h }
		end := y + body_line_h * f64(if lines.len > 0 { lines.len } else { 1 }) + quote_space +
			reaction_space
		layout.rows << MsgRow{
			y:             y
			end:           end
			starts_group:  starts_group
			right_aligned: right_aligned
			body_w:        fitted_width
			lines:         lines
			reactions:     reactions
		}
		y = end
	}
	return y + 12
}

// Include part of the next screen above and below so small scroll updates
// can still paint the retained elements before the next build.
fn transcript_range(rows []MsgRow, scroll f64, height f64) (int, int) {
	top := scroll - height / 2
	bottom := scroll + height * 1.5
	mut lo := 0
	mut hi := rows.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if rows[mid].end <= top {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	mut end := lo
	for end < rows.len && rows[end].y - 22 < bottom {
		end++
	}
	return lo, end
}

fn scroll_extent(height f64) ui2.Element {
	return ui2.view('', ui2.rect(0, 0, 0, height), ui2.BoxStyle{ transparent: true }, [])
}

// image_message draws an image message: the local copy once there is one,
// otherwise a box saying what is happening. A failed one retries on tap.
fn image_message(mut a App, m MsgItem, frame ui2.Rect) ui2.Element {
	if m.file.blurred && !a.revealed_images[m.file.id] {
		return ui2.button('image_reveal:${m.file.id}', 'Reveal image', frame, box(c_panel, 8),
			centered(c_accent, 13, true))
	}
	st := image_state(mut a, m.chat_id, m.file)
	if st.status == .ready {
		// Shown in the open chat: this device now keeps the image, so an
		// ephemeral one may be erased from the server.
		if m.file.ephemeral && !st.acked && a.screen == .chat && a.chat.id == m.chat_id {
			ack_image(mut a, m.chat_id, m.file.id)
		}
		thumbnail := ui2.button_view('image:${m.id}', frame, ui2.BoxStyle{ transparent: true }, [
			ui2.Element{
				...ui2.image('', st.path, ui2.rect(0, 0, frame.width, frame.height))
				accessibility_label: m.file.name
			},
		])
		return ui2.with_action(thumbnail, 'image_open:${image_key(m.chat_id, m.file.id)}')
	}
	note := match st.status {
		.loading { 'Loading image…' }
		.removed { 'Image no longer available' }
		else { 'Could not load image. Tap to retry.' }
	}
	inner := [
		label(note, ui2.rect(8, 0, frame.width - 16, frame.height), ui2.TextStyle{
			color:  c_dim
			size:   13
			align:  .center
			valign: .middle
			lines:  3
		}),
	]
	if st.status == .failed {
		return ui2.button_view('image_retry:${m.chat_id}:${m.file.id}', frame, box(c_panel, 8),
			inner)
	}
	return ui2.view('', frame, box(c_panel, 8), inner)
}

// send_status marks one of the user's own messages, as in Telegram: a clock
// while sending, one check once the server has it, two once another member
// read it, a red ! when it failed.
fn send_status(a &App, m MsgItem, frame ui2.Rect) ui2.Element {
	text, color := match m.state {
		.pending { '◷', c_dim }
		.failed { '!', c_danger }
		else {
			if m.id > 0 && m.id <= a.read_up_to { '✓✓', c_accent } else { '✓', c_dim }
		}
	}
	return label(text, frame, ui2.TextStyle{
		color: color
		size:  13
		bold:  m.state == .failed
		align: .right
	})
}

fn chat_screen(mut a App, b ui2.Rect, top f64) []ui2.Element {
	mut out := []ui2.Element{}
	title := if a.chat.server_id > 0 { '# ${a.chat.name}' } else { a.chat.name }
	$if android {
		out << header(b.width, top, title, 'back', '‹ Back', if a.chat.can_call {
			'call_start'
		} else {
			''
		}, 'Call')
	} $else {
		out << header(b.width, top, title, 'back', '‹ Back', '', '')
	}
	bottom := a.bottom_inset
	status_h := if a.status != '' { 28.0 } else { 0.0 }
	reply_h := if a.reply_to_id > 0 { reply_quote_h + 2 * reply_gap } else { 0.0 }
	list_y := top + header_h
	send_w := 72.0
	// Touch screens have no Cmd+V: offer the clipboard's image as a button.
	paste_w := if clipboard_image(mut a) { 64.0 } else { 0.0 }
	photo_w := if platform_has_photo_picker() { 70.0 } else { 0.0 }
	field_w := b.width - 10 - send_w - 14 - paste_w - photo_w
	available_h := b.height - list_y - bottom - status_h - reply_h
	previous_field_h := a.composer_layout.height
	field, field_h := chat_composer(mut a, 'Message ${title}', field_w, available_h - 2 * composer_pad)
	composer_h := field_h + 2 * composer_pad
	list_h := math.max(0.0, available_h - composer_h)
	width := transcript_width()
	content_h := a.transcript_layout.update(a.msgs, width, a.mobile_messages_left)
	offset := if a.has_more { older_h } else { 0.0 }
	transcript_id := 'transcript_${a.chat.id}_${a.transcript_gen}'
	old_scroll := volt_scroll_offset(transcript_id)
	if field_h > previous_field_h && previous_field_h > 0
		&& old_scroll + list_h + field_h - previous_field_h >= content_h + offset - 2 * line_h {
		// Keep the newest messages visible when the composer grows at the end.
		a.scroll_bottom = 2
	}
	mut scroll := old_scroll
	if a.keep_offset != 0 {
		a.scroll_target = old_scroll + a.keep_offset
		a.scroll_builds = 2
		a.keep_offset = 0
	}
	if a.scroll_bottom > 0 {
		a.scroll_target = content_h + offset
		a.scroll_builds = a.scroll_bottom
		a.scroll_bottom = 0
	}
	if a.scroll_builds > 0 {
		volt_scroll_to_offset(transcript_id, a.scroll_target)
		scroll = volt_scroll_offset(transcript_id)
		if a.transcript_new {
			// The fresh scroll view will apply the requested position as it mounts.
			scroll = a.scroll_target
		}
		a.scroll_builds--
		if a.scroll_builds > 0 {
			// Clamped to the old range now, the next build reaches the new end.
			volt_after(0, fn () {})
		}
	}
	a.transcript_new = false
	mut children := []ui2.Element{}
	mut first_row := 0
	mut end := a.msgs.len
	$if android || (macos && ui2_custom_rendering ?) {
		scroll = math.clamp(scroll, 0.0, math.max(0.0, content_h + offset - list_h))
		first_row, end = transcript_range(a.transcript_layout.rows, scroll - offset, list_h)
		// Keep the same full scroll range when only the visible rows are mounted.
		children << scroll_extent(content_h + offset - 12)
	}
	if a.has_more && first_row == 0 {
		children << ui2.button('older', if a.loading_older {
			'Loading…'
		} else {
			'Load earlier messages'
		}, ui2.rect(pad, 8, b.width - 2 * pad, 36), box(c_panel, 8), centered(c_accent,
			14, false))
	}
	for i in first_row .. end {
		m := a.msgs[i]
		row := a.transcript_layout.rows[i]
		y := row.y + offset
		mut ty := y
		right_edge := b.width - msg_x
		body_x := if row.right_aligned { right_edge - row.body_w } else { msg_x }
		reply_x := if row.right_aligned { body_x - reply_action_w } else { body_x + row.body_w }
		reaction_x := if row.right_aligned {
			reply_x - reaction_action_w
		} else {
			reply_x + reply_action_w
		}
		body_line_h := if m.reply_to_id > 0 { reply_line_h } else { line_h }
		if row.starts_group {
			top_y := y - 22
			avatar_x := if row.right_aligned { b.width - pad - 36 } else { pad }
			children << avatar(m.user, avatar_x, top_y + 2, 36, false)
			name_style := style(username_color(m.user), 15, true)
			timestamp := clock_time(m.time)
			if row.right_aligned {
				time_style := style(c_dim, 12, false)
				time_w := volt_measure_text_width(timestamp, time_style) + 4
				time_x := right_edge - time_w
				name_w := math.min(volt_measure_text_width(m.user, name_style) + 4, width - time_w - 6)
				children << label(m.user, ui2.rect(time_x - name_w - 6, top_y, name_w, 20),
					name_style)
				children << label(timestamp, ui2.rect(time_x, top_y + 2, time_w, 18), time_style)
			} else {
				$if android {
					time_style := ui2.TextStyle{
						color: c_dim
						size:  12
						align: .right
					}
					time_w := volt_measure_text_width(timestamp, time_style) + 4
					time_x := msg_x + width - time_w
					children << label(m.user, ui2.rect(msg_x, top_y, width - time_w - 6, 20), name_style)
					children << label(timestamp, ui2.rect(time_x, top_y + 2, time_w, 18), time_style)
				} $else {
					name_w := volt_measure_text_width(m.user, name_style) + 4
					children << label(m.user, ui2.rect(msg_x, top_y, name_w, 20), name_style)
					children << label(timestamp, ui2.rect(msg_x + name_w + 6, top_y + 2, 120, 18), style(c_dim, 12, false))
				}
			}
		}
		mut body_end := row.end + offset
		if row.reactions.len > 0 {
			body_end -= row.reactions.last().y + reaction_chip_h
			chips_x := if row.right_aligned { right_edge - width } else { msg_x }
			for j, frame in row.reactions {
				children << reaction_chip(m, m.reactions[j], a.user_id,
					ui2.rect(chips_x + frame.x, body_end + frame.y, frame.width, frame.height))
			}
		}
		if m.reply_to_id > 0 {
			key := if m.id > 0 { m.id.str() } else { m.client_id }
			quote_w := math.min(reply_quote_max_w, width)
			quote_x := if row.right_aligned { right_edge - quote_w } else { msg_x }
			children << reply_quote('quote:${key}', reply_source(a, m.reply_to_id), quote_x,
				body_end - reply_quote_h, quote_w)
		}
		if row.image_h > 0 {
			$if android {
				// Keep previews near the viewport so a native scroll can move
				// a short distance before rebuilding without showing gaps.
				if a.image_viewer.path != '' || y + row.image_h <= scroll - 24 || y >= scroll + list_h + 24 {
					continue
				}
			}
			children << image_message(mut a, m, ui2.rect(body_x, ty, row.image_w, row.image_h))
			if m.id > 0 {
				children << reply_action(m.id, reply_x, y, !row.right_aligned && row.image_w > row.body_w)
				children << reaction_action(m.id, reaction_x, y, !row.right_aligned && row.image_w > row.body_w + reply_action_w)
			}
			if m.state != .received {
				status_x := body_x + row.image_w + if row.right_aligned { 0.0 } else { 4.0 }
				children << send_status(a, m, ui2.rect(status_x, ty + row.image_h - line_h,
					status_w, line_h))
			}
			continue
		}
		if m.id > 0 {
			children << reply_action(m.id, reply_x, y, false)
			children << reaction_action(m.id, reaction_x, y, false)
		}
		h := body_line_h * f64(if row.lines.len > 0 { row.lines.len } else { 1 })
		inset := if row.right_aligned { outgoing_pad } else { 0.0 }
		status_x := row.body_w - inset - status_w
		text_w := if m.state != .received { status_x - inset } else { row.body_w }
		bubble_frame := ui2.rect(body_x, y, row.body_w, h)
		bubble_style := if row.right_aligned { box(c_outgoing, 8) } else { box(c_bg, 0) }
		if m.state == .failed {
			// The whole message retries on tap.
			mut inner := []ui2.Element{}
			for j, line in row.lines {
				inner << label(line, ui2.rect(inset, body_line_h * j, text_w, body_line_h),
					message_text_style(m, c_dim))
			}
			inner << send_status(a, m, ui2.rect(status_x, h - line_h, status_w, line_h))
			children << ui2.button_view('resend:${m.client_id}', bubble_frame, bubble_style, inner)
			continue
		}
		if row.right_aligned {
			children << ui2.view('', bubble_frame, bubble_style, [])
		}
		for line in row.lines {
			if line != '' {
				children << label(line, ui2.rect(body_x + inset, ty, text_w, body_line_h),
					message_text_style(m, c_text))
			}
			ty += body_line_h
		}
		if m.state != .received {
			children << send_status(a, m, ui2.rect(body_x + status_x, y + h - line_h, status_w,
				line_h))
		}
	}
	if a.msgs.len == 0 {
		children << empty_note(if a.loading_older {
			'Loading…'
		} else {
			'No messages yet. Say hi!'
		},
			32, b.width)
	}
	out << ui2.Element{
		...ui2.scroll(transcript_id, ui2.rect(0, list_y, b.width, list_h), c_bg, children)
		enabled: a.image_viewer.path == ''
	}
	mut y := list_y + list_h
	if status_h > 0 {
		out << ui2.view('status', ui2.rect(0, y, b.width, status_h), box(c_panel, 0), [
			label(a.status, ui2.rect(pad, 5, b.width - 2 * pad, 18), style(c_danger, 13, false)),
		])
		y += status_h
	}
	if reply_h > 0 {
		out << ui2.view('reply_composer', ui2.rect(0, y, b.width, reply_h), box(c_nav, 0), [
			reply_quote('reply_draft', reply_source(a, a.reply_to_id), composer_pad, reply_gap,
				b.width - 2 * composer_pad - 36),
			ui2.Element{
				...ui2.button('cancel_reply', '×', ui2.rect(b.width - 42, reply_gap, 34, 34),
					box(c_input, 8), centered(c_text, 20, false))
				accessibility_label: 'Cancel reply'
			},
		])
		y += reply_h
	}
	button_y := composer_pad + field_h - composer_button_h
	mut bar := [
		field,
		primary_button('send', if a.sending > 0 { '…' } else { 'Send' }, ui2.rect(b.width - send_w - 10,
			button_y, send_w, composer_button_h), true),
	]
	if paste_w > 0 {
		bar << ui2.button('paste_image', if photo_w > 0 { 'Paste' } else { 'Image' }, ui2.rect(b.width - send_w - 10 - paste_w,
			button_y, paste_w - 4, composer_button_h), box(c_input, 8), centered(c_accent, 14,
			true))
	}
	if photo_w > 0 {
		picking := a.photo_pick.request != 0
		bar << ui2.Element{
			...ui2.button('pick_photo', if picking { '…' } else { 'Photos' }, ui2.rect(b.width - send_w - 10 - paste_w - photo_w,
				button_y, photo_w - 4, composer_button_h), box(c_input, 8), centered(c_accent,
				14, true))
			enabled: !picking
		}
	}
	out << ui2.view('composer_bar', ui2.rect(0, y, b.width, composer_h + bottom), box(c_nav,
		0), bar)
	return out
}

// ── Settings ──────────────────────────────────────────────────────

fn settings_screen(a &App, b ui2.Rect, top f64) []ui2.Element {
	mut content := []ui2.Element{}
	mut y := 24.0
	content << avatar(a.username, (b.width - 72) / 2, y, 72, false)
	y += 84
	content << label(a.username, ui2.rect(pad, y, b.width - 2 * pad, 26), centered(c_text, 20,
		true))
	y += 30
	content << label('Messages are end-to-end encrypted', ui2.rect(pad, y, b.width - 2 * pad, 20),
		centered(c_online, 13, false))
	y += 40
	row_width := b.width - 2 * pad
	alignment_label := 'Show my messages on the left'
	content << ui2.view('', ui2.rect(pad, y, row_width, 48), box(c_panel, 10), [
		label(alignment_label, ui2.rect(14, 0, row_width - 88, 48), ui2.TextStyle{
			color:  c_text
			size:   15
			lines:  2
			valign: .middle
		}),
		ui2.switch_control(ui2.SwitchConfig{
			id:                  'mobile_messages_left'
			frame:               ui2.rect(row_width - 70, 0, 60, 48)
			active:              a.mobile_messages_left
			enabled:             !a.alignment_busy
			accessibility_label: alignment_label
			style:               ui2.SwitchStyle{ active_track_color: c_accent }
		}),
	])
	y += 56
	if a.alignment_error != '' {
		content << label(a.alignment_error, ui2.rect(pad + 14, y, row_width - 28, 20), style(c_danger, 13, false))
		y += 28
	}
	rows := [
		['Server', base_url.all_after('://')],
		['Version', app_version],
	]
	for r in rows {
		content << ui2.view('', ui2.rect(pad, y, row_width, 48), box(c_panel, 10), [
			label(r[0], ui2.rect(14, 14, 120, 20), style(c_dim, 15, false)),
			label(r[1], ui2.rect(134, 14, b.width - 2 * pad - 148, 20), ui2.TextStyle{
				color: c_text
				size:  15
				align: .right
			}),
		])
		y += 56
	}
	if platform_has_notifications() {
		content << ui2.button('notification_settings', 'Notifications  ›', ui2.rect(pad, y, row_width,
			48), box(c_panel, 10), centered(c_text, 16, false))
		y += 56
		content << ui2.button('battery_settings', 'Battery optimization  ›', ui2.rect(pad, y, row_width,
			48), box(c_panel, 10), centered(c_text, 16, false))
		y += 56
	}
	y += 16
	content << ui2.button('logout', 'Sign out', ui2.rect(pad, y, row_width, 48), box(c_panel,
		10), centered(c_danger, 16, true))
	list_y := top + header_h
	return [
		header(b.width, top, 'Settings', 'back', '‹ Back', '', ''),
		ui2.scroll('settings_scroll', ui2.rect(0, list_y, b.width,
			math.max(0.0, b.height - list_y - a.bottom_inset)), c_bg, content),
	]
}
