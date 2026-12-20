// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math
import time
import ui

const header_h = 64.0
const tabs_h = 48.0
const row_h = 54.0
const composer_button_h = 44.0
const composer_pad = 5.0
const pad = 16.0
const line_h = 23.0
const text_size = 15.0
const older_h = 48.0

fn style(color u32, size f64, bold bool) ui.TextStyle {
	return ui.TextStyle{
		color:       color
		size:        size
		bold:        bold
		font_family: interface_font_family(app().appearance.saved.interface_font, bold)
	}
}

fn centered(color u32, size f64, bold bool) ui.TextStyle {
	return ui.TextStyle{
		...style(color, size, bold)
		align: .center
	}
}

fn label(text string, frame ui.Rect, st ui.TextStyle) ui.Element {
	return ui.label('', text, frame, ui.TextStyle{
		...st
		font_family: if st.font_family != '' {
			st.font_family
		} else {
			interface_font_family(app().appearance.saved.interface_font, st.bold)
		}
	})
}

fn box(bg u32, radius f64) ui.BoxStyle {
	return ui.BoxStyle{
		bg:     bg
		radius: radius
	}
}

fn bordered_box(bg u32, radius f64, border u32) ui.BoxStyle {
	return ui.BoxStyle{
		bg:            bg
		radius:        radius
		border_color:  border
		border_left:   1
		border_top:    1
		border_right:  1
		border_bottom: 1
	}
}

fn field_box() ui.BoxStyle {
	return bordered_box(theme().input, 10, theme().line)
}

fn primary_button(id string, title string, frame ui.Rect, enabled bool) ui.Element {
	return ui.Element{
		...ui.button(id, title, frame, box(if enabled { theme().accent } else { theme().input }, 10),
			centered(if enabled { theme().nav } else { theme().dim }, 15, true))
		enabled: enabled
	}
}

fn secondary_button(id string, title string, frame ui.Rect, enabled bool) ui.Element {
	return ui.Element{
		...ui.button(id, title, frame, box(theme().input, 8),
			centered(if enabled { theme().text } else { theme().dim }, 14, false))
		enabled: enabled
	}
}

fn link_button(id string, title string, frame ui.Rect, color u32) ui.Element {
	return ui.button(id, title, frame, ui.BoxStyle{ transparent: true, radius: 8 },
		centered(color, 15, false))
}

// The Android outlines use the same paths as the corresponding web controls.
fn icon_button(id string, name string, icon string, fallback string, frame ui.Rect, bg ui.BoxStyle, color u32, size f64, enabled bool) ui.Element {
	$if android {
		image := ui.Element{
			...ui.image('', 'drawable:volt_${icon}', ui.rect((frame.width - size) / 2,
				(frame.height - size) / 2, size, size))
			text_style: style(color, size, false)
		}
		return ui.Element{
			...ui.button_view(id, frame, bg, [image])
			accessibility_label: name
			enabled:             enabled
		}
	}
	return ui.Element{
		...ui.button(id, fallback, frame, bg, centered(color, size, false))
		accessibility_label: name
		enabled:             enabled
	}
}

fn chat_list_age(unix i64) string {
	if unix <= 0 {
		return ''
	}
	if time.now().unix() - unix < 60 {
		return 'now'
	}
	return time.unix(unix).relative_short().trim_string_right(' ago')
}

fn clock_time(unix i64) string {
	t := time.unix(unix).local()
	now := time.now()
	if t.year == now.year && t.month == now.month && t.day == now.day {
		return t.hhmm()
	}
	if app().active_language == .japanese {
		return '${int(t.month)}月${t.day}日 ${t.hhmm()}'
	}
	if app().active_language == .russian {
		return '${t.day} ${russian_months[int(t.month) - 1]} ${t.hhmm()}'
	}
	return '${t.custom_format('MMM D')} ${t.hhmm()}'
}

fn page_header(width f64, top f64, title string, subtitle string, navigation bool, chat_header bool, can_call bool, can_rename bool, can_thread bool) ui.Element {
	y := top + (header_h - 44) / 2
	title_x := if navigation { 58.0 } else { pad }
	media_right := if can_call { 102.0 } else { 52.0 }
	rename_right := if can_rename { 44.0 } else { 0.0 }
	search_right := media_right + rename_right + 44
	thread_right := search_right + if can_thread { 36.0 } else { 0.0 }
	title_w := width - title_x - if chat_header { thread_right + 4 } else { pad }
	title_y := if subtitle == '' { y + 10 } else { y + 2 }
	action_bg := ui.BoxStyle{ transparent: true, radius: 9 }
	mut children := [
		if can_rename {
			ui.Element{
				...ui.button_view('chat_music_profile', ui.rect(title_x, y, title_w, 44), action_bg, [
					label(title, ui.rect(0, title_y - y, title_w, 24), style(theme().text, 16, true)),
				])
				accessibility_label: tr('View profile') + ' ' + title
			}
		} else {
			label(title, ui.rect(title_x, title_y, title_w, 24), style(theme().text, 16, true))
		},
		ui.view('', ui.rect(0, top + header_h - 1, width, 1), box(theme().line, 0), []),
	]
	if subtitle != '' {
		children << label(subtitle, ui.rect(title_x, y + 25, title_w, 16), style(theme().dim, 11,
			false))
	}
	if navigation {
		children << icon_button('back', if subtitle == '' {
			tr('Back')
		} else {
			tr('Open conversations')
		},
			if subtitle == '' { 'back' } else { 'menu' }, '‹', ui.rect(8, y, 44, 44),
			action_bg, theme().dim, 20, true)
	}
	if chat_header {
		children << icon_button('open_history_search', tr('Search messages'), 'search', '⌕',
			ui.rect(width - search_right, y, 44, 44), action_bg, theme().dim, 20, true)
		children << icon_button('open_media', tr('Media'), 'photo', tr('Media'),
			ui.rect(width - media_right, y, 44, 44), action_bg, theme().dim, 13, true)
	}
	if can_thread {
		children << ui.Element{
			...ui.button('open_threads', '#', ui.rect(width - thread_right, y, 36, 44),
				action_bg, centered(theme().dim, 20, false))
			accessibility_label: tr('Threads')
		}
	}
	if can_rename {
		children << icon_button('rename_contact', tr('Rename contact'), 'edit', '✎',
			ui.rect(width - media_right - rename_right, y, 44, 44), action_bg, theme().dim, 20, true)
	}
	if can_call {
		children << icon_button('call_start', tr('Call'), 'call', tr('Call'),
			ui.rect(width - 52, y, 44, 44), action_bg, theme().dim, 20, true)
	}
	return ui.view('header', ui.rect(0, 0, width, top + header_h), box(theme().bg, 0), children)
}

// ── Login ─────────────────────────────────────────────────────────

fn login_screen(a &App, b ui.Rect, top f64) []ui.Element {
	w := math.min(400.0, b.width - 2 * pad)
	x := (b.width - w) / 2
	card_pad := 22.0
	field_w := w - 2 * card_pad
	button_text := if a.busy { tr('Signing in…') } else { tr('Sign in') }
	mut form := [
		label(tr('Sign in'), ui.rect(card_pad, 18, field_w, 30), centered(theme().text, 22, true)),
		ui.text_field_with_submit('login_user', 'login_next', tr('Username'), '', ui.rect(card_pad,
			64, field_w, 46), field_box(), style(theme().text, 15, false), ui.keyboard_default),
		ui.with_secure_entry(ui.text_field_with_submit('login_pass', 'login', tr('Password'),
			'', ui.rect(card_pad, 122, field_w, 46), field_box(), style(theme().text, 15, false),
			ui.keyboard_default)),
		primary_button('login', button_text, ui.rect(card_pad, 186, field_w, 46), !a.busy),
	]
	status := error_text(a.status)
	mut form_h := 248.0
	if status != '' && status != button_text {
		color := if a.busy { theme().dim } else { theme().danger }
		for line in volt_wrap_text_to_width(status, style(color, 13, false), field_w) {
			form << label(line, ui.rect(card_pad, form_h - 8, field_w, 18),
				centered(color, 13, false))
			form_h += 18
		}
	}
	form << secondary_button('register', tr('Create account'), ui.rect(card_pad, form_h,
		field_w, 44), !a.busy)
	form_h += 50
	for line in volt_wrap_text_to_width(tr('Sign up in your browser, then return here to sign in.'),
		style(theme().dim, 13, false), field_w) {
		form << label(line, ui.rect(card_pad, form_h, field_w, 18), centered(theme().dim, 13, false))
		form_h += 18
	}
	form_h += 12
	language := language_setting(a, ui.rect(card_pad, form_h, field_w, 0))
	form << language
	form_h += language.frame.height + 18
	available_h := b.height - top - a.bottom_inset
	brand_h := if available_h >= form_h + 70 { 52.0 } else { 0.0 }
	y := top + math.max(8.0, (available_h - form_h - brand_h) / 2)
	mut out := []ui.Element{}
	if brand_h > 0 {
		out << label('Volt', ui.rect(x, y, w, 32), centered(theme().accent, 20, true))
	}
	out << ui.view('login_card', ui.rect(x, y + brand_h, w, form_h),
		bordered_box(theme().panel, 16, theme().line), form)
	return out
}

fn unlock_screen(a &App, b ui.Rect, top f64) []ui.Element {
	w := if b.width - 2 * pad > 420 { 420.0 } else { b.width - 2 * pad }
	x := (b.width - w) / 2
	mut y := top + if b.height > 640 { b.height * 0.16 } else { 40.0 }
	mut out := []ui.Element{}
	out << label(tr('Unlock messages'), ui.rect(x, y, w, 30), centered(theme().text, 24, true))
	y += 44
	for line in volt_wrap_text_to_width(tr('Your account uses a separate encryption key. Enter it to read and send messages.'),
		style(theme().dim, 15, false), w) {
		out << label(line, ui.rect(x, y, w, 20), centered(theme().dim, 15, false))
		y += 20
	}
	y += 24
	out << ui.with_secure_entry(ui.text_field_with_submit('unlock_key', 'unlock', tr('Encryption key'),
		'', ui.rect(x, y, w, 46), field_box(), style(theme().text, 16, false), ui.keyboard_default))
	y += 66
	out << primary_button('unlock', if a.busy { tr('Unlocking…') } else { tr('Unlock') }, ui.rect(x,
		y, w, 48), !a.busy)
	y += 60
	out << link_button('logout', tr('Sign out'), ui.rect(x, y, w, 40), theme().dim)
	y += 52
	if a.status != '' {
		for line in volt_wrap_text_to_width(error_text(a.status), style(theme().danger, 14, false), w) {
			out << label(line, ui.rect(x, y, w, 20), centered(if a.busy { theme().dim } else { theme().danger },
				14, false))
			y += 20
		}
	}
	return out
}

// ── Home: conversations and servers ───────────────────────────────

const avatar_backgrounds = [u32(0x262933), u32(0x283b3b), 0x3c3146, 0x40372e]
const avatar_foregrounds = [u32(0x96a3ff), u32(0x91cfbe), 0xd5a7ec, 0xe3bc8b]

fn avatar_tone(name string) int {
	mut codepoints := 0
	for character in name.runes() {
		codepoints += int(character)
	}
	return codepoints % avatar_backgrounds.len
}

fn avatar(name string, x f64, y f64, size f64, server bool, photo string) ui.Element {
	runes := name.trim_string_left('tg ').trim_left('#@ ').runes()
	letters := if runes.len > 2 { runes[..2] } else { runes }
	initials := if letters.len > 0 { letters.string().to_upper() } else { '?' }
	tone := if server { 0 } else { avatar_tone(name) }
	bg := if server { bordered_box(theme().input, 12, theme().line) } else { box(avatar_backgrounds[tone], 10) }
	mut children := [
		label(initials, ui.rect(0, 0, size, size), centered(if server { theme().accent } else { avatar_foregrounds[tone] },
			size * 0.34, true)),
	]
	if photo != '' {
		children << ui.Element{
			...ui.image('profile_avatar', photo, ui.rect(0, 0, size, size))
			box: ui.BoxStyle{ radius: 10, transparent: true }
		}
	}
	return ui.view('', ui.rect(x, y, size, size), bg, children)
}

fn badge(count int, right f64, y f64) ui.Element {
	text := if count > 99 { '99+' } else { count.str() }
	w := 12.0 + 6 * text.len
	return ui.view('', ui.rect(right - w, y, w, 18), box(0x6574dc, 6), [
		label(text, ui.rect(0, 0, w, 18), ui.TextStyle{
			color:  0xffffff
			size:   10
			bold:   true
			align:  .center
			valign: .middle
		}),
	])
}

fn list_row(id string, y f64, width f64, title string, subtitle string, subtitle_color u32, unread int, square bool, online bool, photo string, age string) ui.Element {
	title_x := 52.0
	age_w := if age == '' { 0.0 } else { 42.0 }
	title_w := width - title_x - age_w - if unread > 0 { 44.0 } else { 12.0 }
	title_y := if subtitle == '' { 0.0 } else { 6.0 }
	title_h := if subtitle == '' { row_h } else { 24.0 }
	mut children := [
		label(title, ui.rect(title_x, title_y, title_w, title_h), style(if unread > 0 {
			theme().accent_text
		} else {
			theme().text
		}, 14, true)),
	]
	if subtitle != '' {
		children << label(subtitle, ui.rect(title_x, 28, title_w, 18), style(subtitle_color,
			12, false))
	}
	if id.starts_with('channel:') {
		children << label('#', ui.rect(10, 0, 32, row_h), centered(theme().dim, 20, false))
	} else {
		children << avatar(title, 10, 11, 32, square, photo)
	}
	if online {
		children << ui.view('', ui.rect(33, 34, 10, 10), bordered_box(theme().online, 5,
			if unread > 0 { theme().outgoing } else { theme().panel }), [])
	}
	if unread > 0 {
		children << badge(unread, width - 10 - age_w, (row_h - 18) / 2)
	}
	if age != '' {
		children << label(age, ui.rect(width - 10 - age_w, 0, age_w, row_h), ui.TextStyle{
			color:  theme().dim
			size:   12
			align:  .right
			valign: .middle
		})
	}
	return ui.Element{
		...ui.button_view(id, ui.rect(pad / 2, y, width, row_h), box(if unread > 0 {
			theme().outgoing
		} else {
			theme().panel
		}, 9), children)
		accessibility_label: (if unread > 0 { '${title}, ${unread} unread' } else { title }) +
			if age != '' { ', ${age}' } else { '' }
	}
}

fn empty_note(text string, y f64, width f64) ui.Element {
	return label(text, ui.rect(pad, y, width - 2 * pad, 22), centered(theme().dim, 15, false))
}

// empty_conversation fills the wide layout's conversation pane until a chat
// is open.
fn empty_conversation(width f64, height f64) ui.Element {
	return label(tr('Select a chat to start messaging'), ui.rect(0, height / 2 - 12, width, 24),
		centered(theme().dim, 15, false))
}

fn home_screen(mut a App, b ui.Rect, top f64) []ui.Element {
	if a.chat_list_timer == 0 && (a.dms.len > 0 || a.channels.len > 0) {
		a.chat_list_timer = volt_after(30, fn () {
			mut a := app()
			a.chat_list_timer = 0
			if chat_list_visible(a) {
				volt_refresh()
			}
		})
	}
	mut out := []ui.Element{}
	sharing := a.incoming_share.payload != ''
	out << page_header(b.width, top, if sharing { tr('Choose a chat') } else { 'Volt' }, '', false,
		false, false, false, false)
	if sharing {
		out << secondary_button('cancel_share', tr('Cancel'), ui.rect(b.width - 96, top + 10,
			80, 44), true)
	} else {
		out << ui.button('open_web_workspace', tr('Web workspace'), ui.rect(b.width - 152, top + 10,
			136, 44), box(theme().input, 9), centered(theme().accent_text, 14, true))
	}
	tabs_y := top + header_h
	half := (b.width - 2 * pad - 4) / 2
	out << ui.view('tabs', ui.rect(0, tabs_y, b.width, tabs_h), box(theme().panel, 0), [
		ui.button('tab:direct', if a.dms.any(it.read_only) {
			tr('Chats')
		} else {
			tr('Direct messages')
		}, ui.rect(pad, 6, half, 40), box(if a.tab == .direct {
			theme().outgoing
		} else {
			theme().panel
		}, 8), centered(if a.tab == .direct { theme().accent_text } else { theme().dim }, 14, true)),
		ui.button('tab:servers', tr('Servers'), ui.rect(pad + half + 4, 6, half, 40), box(if a.tab == .servers {
			theme().outgoing
		} else {
			theme().panel
		}, 8), centered(if a.tab == .servers { theme().accent_text } else { theme().dim }, 14, true)),
	])
	list_y := tabs_y + tabs_h
	profile_h := 62.0
	mut status_h := 0.0
	if a.status != '' && !a.busy {
		status_h = 52
	}
	list_h := math.max(0.0, b.height - list_y - a.bottom_inset - status_h - profile_h)
	row_w := b.width - pad
	id, count, row_y := if a.tab == .direct {
		'list_direct', a.dms.len, 8.0
	} else if a.server.id == 0 {
		'list_servers', a.servers.len, 8.0
	} else {
		'list_channels_${a.server.id}', a.channels.len, 76.0
	}
	mut rows := []ui.Element{}
	mut first_row := 0
	mut end := count
	$if android || (macos && ui_custom_rendering ?) {
		if count > 0 {
			layout := ui.virtual_list_fixed(count, row_h, 0) or { panic(err) }
			range := layout.range(math.max(0.0, list_h), volt_scroll_offset(id) - row_y, 4)
			first_row, end = range.start, range.end
			rows << scroll_extent(row_y + range.total)
		}
	}
	if a.tab == .direct {
		for i in first_row .. end {
			chat := a.dms[i]
			subtitle := if chat.read_only {
				tr('Read-only channel')
			} else if chat.is_partner_online {
				tr('online')
			} else {
				''
			}
			rows << list_row('chat:${chat.id}', row_y + row_h * i, row_w, chat.display_name(), subtitle, if chat.is_partner_online {
				theme().online
			} else {
				theme().dim
			}, chat.nr_unread, false, chat.is_partner_online, avatar_path(mut a, chat.avatar_user_id),
				chat_list_age(chat.last_message_time))
		}
		if a.dms.len == 0 {
			rows << empty_note(if a.busy { tr('Loading…') } else { tr('No conversations yet') }, 32,
				b.width)
		}
	} else if a.server.id == 0 {
		for i in first_row .. end {
			server := a.servers[i]
			subtitle := if server.long_name != '' && server.long_name != server.name {
				server.long_name
			} else {
				tr('Server')
			}
			rows << list_row('server:${server.id}', row_y + row_h * i, row_w, server.name, subtitle, theme().dim,
				server.nr_unread, true, false, '', '')
		}
		if a.servers.len == 0 {
			rows << empty_note(if a.busy {
				tr('Loading…')
			} else {
				tr('You have not joined any servers')
			},
				32, b.width)
		}
	} else {
		rows << icon_button('servers_back', tr('All servers'), 'back', '‹', ui.rect(8, 4, 44, 44),
			ui.BoxStyle{ transparent: true, radius: 9 }, theme().dim, 20, true)
		rows << label(a.server.name, ui.rect(56, 4, b.width - 56 - pad, 44), style(theme().text, 16, true))
		rows << label(tr('CHANNELS'), ui.rect(pad, 53, row_w, 18), style(theme().dim, 11, true))
		for i in first_row .. end {
			chat := a.channels[i]
			rows << list_row('channel:${chat.id}', row_y + row_h * i, row_w, chat.name, '', theme().dim,
				chat.nr_unread, true, false, '', chat_list_age(chat.last_message_time))
		}
		if a.channels.len == 0 {
			rows << empty_note(tr('Loading channels…'), row_y + 24, b.width)
		}
	}
	out << ui.scroll(id, ui.rect(0, list_y, b.width, list_h), theme().panel, rows)
	volt_pull_refresh(id, 'refresh:${id}', list_refreshing(a, id))
	if status_h > 0 {
		sy := list_y + list_h
		out << ui.view('status', ui.rect(0, sy, b.width, status_h), box(theme().panel, 0), [
			label(error_text(a.status), ui.rect(pad, 8, b.width - 2 * pad - 90, 36), ui.TextStyle{
				color: theme().danger
				size:  13
				lines: 2
			}),
			ui.button('retry', tr('Retry'), ui.rect(b.width - pad - 80, 8, 80, 36), box(theme().input,
				8), centered(theme().text, 14, true)),
		])
	}
	profile_y := list_y + list_h + status_h
	own_name_w := b.width - if !sharing && music_available() { 174.0 } else { 124.0 }
	mut profile := [
		ui.view('', ui.rect(0, 0, b.width, 1), box(theme().line, 0), []),
		ui.Element{
			...ui.button_view('own_music_profile', ui.rect(0, 0, own_name_w, profile_h),
				ui.BoxStyle{ transparent: true }, [
					avatar(a.visible_name(), pad, 14, 34, false, avatar_path(mut a, a.user_id)),
					label(a.visible_name(), ui.rect(60, 0, own_name_w - 60, profile_h),
						style(theme().text, 14, true)),
				])
			accessibility_label: tr('View profile')
		},
	]
	if !sharing {
		if music_available() {
			profile << icon_button('open_music_library', tr('Music'), '', '♫', ui.rect(b.width - 106, 9, 44, 44),
				box(theme().input, 10), theme().accent, 20, true)
		}
		profile << icon_button('settings', tr('Settings'), 'settings', '⚙', ui.rect(b.width - 56, 9,
			44, 44), box(theme().input, 10), theme().dim, 20, true)
	}
	out << ui.view('profile', ui.rect(0, profile_y, b.width, profile_h + a.bottom_inset),
		box(theme().panel, 0), profile)
	return out
}

// ── Conversation ──────────────────────────────────────────────────

const max_image_zoom = 4.0
const image_zoom_step = 1.5
const image_drag_slop = 8.0

struct ImageViewer {
	key  string
	path string
	size ui.ImageSize
mut:
	viewport   ui.Rect
	zoom       f64 = 1.0
	offset_x   f64
	offset_y   f64
	dragging   bool
	drag_x     f64
	drag_y     f64
	drag_moved f64
}

fn open_image(mut a App, key string) {
	st := a.images[key] or { return }
	if a.screen != .chat || st.status != .ready {
		return
	}
	volt_dismiss_keyboard()
	a.image_viewer = ImageViewer{
		key:  key
		path: st.path
		size: ui.image_natural_size(st.path) or { ui.ImageSize{} }
	}
}

// image_viewer_frame fits the image into the viewer at its current zoom and
// pan. At 1x with no pan it is the plain contain rect.
fn image_viewer_frame(image ImageViewer, b ui.Rect) ui.Rect {
	if image.size.width <= 0 || image.size.height <= 0 {
		return b
	}
	fit := math.min(b.width / image.size.width, b.height / image.size.height)
	width := image.size.width * fit * image.zoom
	height := image.size.height * fit * image.zoom
	offset_x, offset_y := image_viewer_offsets(image, b)
	return ui.rect((b.width - width) / 2 + offset_x, (b.height - height) / 2 + offset_y, width,
		height)
}

// image_viewer_offsets keeps the image centered while it is smaller than the
// viewer and covering it once it is larger, like the Android zoom view.
fn image_viewer_offsets(image ImageViewer, b ui.Rect) (f64, f64) {
	if image.size.width <= 0 || image.size.height <= 0 {
		return 0, 0
	}
	fit := math.min(b.width / image.size.width, b.height / image.size.height)
	width := image.size.width * fit * image.zoom
	height := image.size.height * fit * image.zoom
	max_x := math.max(0, (width - b.width) / 2)
	max_y := math.max(0, (height - b.height) / 2)
	return math.clamp(image.offset_x, -max_x, max_x), math.clamp(image.offset_y, -max_y, max_y)
}

fn image_viewer_clamp(mut a App) {
	x, y := image_viewer_offsets(a.image_viewer, a.image_viewer.viewport)
	a.image_viewer.offset_x = x
	a.image_viewer.offset_y = y
}

fn image_viewer_zoom(mut a App, factor f64) {
	a.image_viewer.zoom = math.clamp(a.image_viewer.zoom * factor, 1.0, max_image_zoom)
	image_viewer_clamp(mut a)
}

// image_viewer_event handles the viewer's zoom buttons and the pointer drags
// that pan a zoomed image. Returns whether the event was consumed.
fn image_viewer_event(mut a App, id string) bool {
	match id {
		'image_zoom_in' {
			image_viewer_zoom(mut a, image_zoom_step)
			return true
		}
		'image_zoom_out' {
			image_viewer_zoom(mut a, 1.0 / image_zoom_step)
			return true
		}
		else {}
	}
	if !id.starts_with('pointer:') {
		return false
	}
	parts := id.split(':')
	if parts.len != 5 || parts[2] != 'full_image' {
		return false
	}
	x := parts[3].f64()
	y := parts[4].f64()
	match parts[1] {
		'down' {
			a.image_viewer.dragging = true
			a.image_viewer.drag_x = x
			a.image_viewer.drag_y = y
			a.image_viewer.drag_moved = 0
		}
		'drag' {
			if !a.image_viewer.dragging {
				return true
			}
			dx := x - a.image_viewer.drag_x
			dy := y - a.image_viewer.drag_y
			a.image_viewer.drag_x = x
			a.image_viewer.drag_y = y
			a.image_viewer.drag_moved += math.abs(dx) + math.abs(dy)
			if a.image_viewer.zoom > 1.0 {
				a.image_viewer.offset_x += dx
				a.image_viewer.offset_y += dy
				image_viewer_clamp(mut a)
			}
		}
		'up' {
			// A press that did not move closes the viewer, like the backdrop.
			if a.image_viewer.dragging && a.image_viewer.drag_moved < image_drag_slop {
				go_back(mut a)
			}
			a.image_viewer.dragging = false
		}
		else {}
	}
	return true
}

// Keep the selected attachment stable as older messages arrive or downloads fail.
fn gallery_images(a &App) ([]FileInfo, int) {
	mut files := []FileInfo{}
	mut selected := -1
	for m in a.msgs {
		f := m.file
		if m.chat_id != a.chat.id || !f.shows_inline() || (f.blurred && !a.revealed_images[f.id]) {
			continue
		}
		key := image_key(m.chat_id, f.id)
		if a.images[key].status in [.removed, .failed] {
			continue
		}
		if key == a.image_viewer.key {
			selected = files.len
		}
		files << f
	}
	return files, selected
}

fn image_viewer(mut a App, b ui.Rect, top f64) ui.Element {
	image := a.image_viewer
	files, index := gallery_images(a)
	browse := files.len > 1 && index >= 0
	height := if browse { b.height - a.bottom_inset - 72 } else { b.height }
	a.image_viewer.viewport = ui.rect(0, 0, b.width, height)
	frame := image_viewer_frame(image, a.image_viewer.viewport)
	draggable := $if android { false } $else { true }
	mut children := [
		ui.Element{
			...ui.button('image_viewer_backdrop', '', ui.rect(0, 0, b.width, b.height), box(0x000000,
				0), ui.TextStyle{})
			accessibility_role: 'presentation'
		},
		ui.Element{
			...ui.image('full_image', image.path, frame)
			draggable: draggable
		},
		ui.Element{
			...ui.button('close_image', '×', ui.rect(b.width - 56, top + 12, 44, 44), box(theme().panel,
				22), centered(theme().text, 26, false))
			accessibility_label: tr('Close image')
		},
	]
	$if !android {
		y := height - 80
		children << ui.Element{
			...ui.button('image_zoom_out', '−', ui.rect(b.width / 2 - 50, y, 44, 44), box(theme().panel,
				22), centered(theme().text, 24, false))
			accessibility_label: tr('Zoom out')
			enabled:             image.zoom > 1.0
		}
		children << ui.Element{
			...ui.button('image_zoom_in', '+', ui.rect(b.width / 2 + 6, y, 44, 44), box(theme().panel,
				22), centered(theme().text, 24, false))
			accessibility_label: tr('Zoom in')
			enabled:             image.zoom < max_image_zoom
		}
	}
	if browse {
		// Only request the visible window, including both adjacent images.
		count := math.min(files.len, math.max(3, int((b.width - 104) / 52)))
		first := math.max(0, math.min(index - count / 2, files.len - count))
		left := (b.width - count * 52) / 2
		for i in first .. first + count {
			f := files[i]
			key := image_key(a.chat.id, f.id)
			st := image_state(mut a, a.chat.id, f)
			rect := ui.rect(left + (i - first) * 52 + 2, height + 10, 48, 48)
			if st.status != .ready {
				children << label('…', rect, centered(theme().dim, 16, false))
				continue
			}
			if i == index && f.ephemeral && !st.acked {
				ack_image(mut a, a.chat.id, f.id)
			}
			bg := if i == index { theme().accent } else { theme().panel }
			thumb := ui.button_view('gallery_thumb:${key}', rect, box(bg, 7), [
				ui.image('', st.path, ui.rect(3, 3, 42, 42)),
			])
			children << ui.Element{
				...ui.with_action(thumb, 'image_open:${key}')
				accessibility_label: '${i + 1} / ${files.len} ${f.name}'
			}
			if i == index - 1 || i == index + 1 {
				prev := i < index
				x := if prev { 4.0 } else { b.width - 48 }
				children << ui.Element{
					...ui.button('image_open:${key}', if prev { '‹' } else { '›' },
						ui.rect(x, height + 12, 44, 44), box(theme().panel, 22), centered(theme().text, 28, false))
					accessibility_label: if prev { tr('Previous image') } else { tr('Next image') }
				}
			}
		}
	}
	return ui.view('image_viewer', b, ui.BoxStyle{ transparent: true }, children)
}

fn send_image_dialog(b ui.Rect, top f64, bottom f64, pending PendingImage) ui.Element {
	video := pending.manifest.is_video
	width := math.min(300.0, b.width - 2 * pad)
	button_w := width - 24
	usable_height := b.height - top - bottom
	choices_height := 206.0
	preview_height := if pending.preview_path == '' {
		0.0
	} else {
		math.max(0.0, math.min(button_w, usable_height - choices_height - 2 * pad - 8))
	}
	choice_y := if preview_height > 0 { 58.0 + preview_height } else { 50.0 }
	send_y := choice_y + 50
	height := send_y + 106
	mut options := [
		label(if video { tr('Send video?') } else { tr('Send image?') },
			ui.rect(12, 8, button_w, 36), centered(theme().text, 17, true)),
		ui.button('send_blurred_image', tr('Send blurred'), ui.rect(12, choice_y, button_w, 44),
			box(theme().input, 8), centered(theme().accent, 15, true)),
		ui.button('send_normal_image', if video { tr('Send video') } else { tr('Send image') },
			ui.rect(12, send_y, button_w, 44),
			box(theme().input, 8), centered(theme().text, 15, true)),
		ui.button('cancel_image', tr('Cancel'), ui.rect(12, send_y + 50, button_w, 44),
			box(theme().panel, 8), centered(theme().dim, 15, false)),
	]
	if preview_height > 0 {
		frame := ui.image_fit_rect(.contain, button_w, preview_height, pending.manifest.width,
			pending.manifest.height, 0.5, 0.5)
		options.insert(1, ui.image('paste_image_preview', pending.preview_path,
			ui.rect(12 + frame.x, 46 + frame.y, frame.width, frame.height)))
	}
	return ui.view('send_image_dialog', b, ui.BoxStyle{ transparent: true }, [
		ui.Element{
			...ui.button('cancel_image_backdrop', '', b, ui.BoxStyle{ transparent: true },
				ui.TextStyle{})
			accessibility_role: 'presentation'
		},
		ui.view('send_image_options', ui.rect((b.width - width) / 2,
			top + math.max(pad, (usable_height - height) / 2), width, height), box(theme().panel, 12), options),
	])
}

fn contact_rename_dialog(a &App, b ui.Rect) ui.Element {
	width := math.min(360.0, b.width - 2 * pad)
	field_w := width - 32
	has_error := a.rename_contact.error != ''
	button_y := if has_error { 166.0 } else { 128.0 }
	height := button_y + 60
	mut fields := [
		label(tr('Rename contact'), ui.rect(16, 12, field_w, 28), style(theme().text, 17, true)),
		ui.text_field_with_submit('contact_nickname', 'save_contact_nickname', a.chat.name,
			a.chat.contact_nickname, ui.rect(16, 46, field_w, 42), field_box(),
			style(theme().text, 15, false), ui.keyboard_default),
		label(tr('Only you can see this name. Clear it to reset.'), ui.rect(16, 92, field_w, 34),
			ui.TextStyle{ color: theme().dim, size: 12, lines: 2 }),
		link_button('cancel_contact_rename', tr('Cancel'), ui.rect(16, button_y, (field_w - 8) / 2, 44), theme().dim),
		primary_button('save_contact_nickname', if a.rename_contact.busy {
			tr('Saving…')
		} else {
			tr('Save')
		},
			ui.rect(20 + field_w / 2, button_y, (field_w - 8) / 2, 44), !a.rename_contact.busy),
	]
	if has_error {
		fields << label(error_text(a.rename_contact.error), ui.rect(16, 128, field_w, 34),
			ui.TextStyle{ color: theme().danger, size: 13, lines: 2 })
	}
	return ui.view('contact_rename_dialog', b, ui.BoxStyle{ transparent: true }, [
		ui.Element{
			...ui.button('cancel_contact_rename_backdrop', '', b, ui.BoxStyle{ transparent: true },
				ui.TextStyle{})
			accessibility_role: 'presentation'
		},
		ui.view('contact_rename_panel', ui.rect((b.width - width) / 2,
			math.max(pad, (b.height - a.bottom_inset - height) / 2), width, height),
			box(theme().panel, 12), fields),
	])
}

struct MsgRow {
	y             f64
	end           f64
	starts_group  bool
	right_aligned bool
	body_w        f64
	lines         []MessageLine
	image_w       f64 // An image message's box; 0 for text.
	image_h       f64
	preview_url   string // A link preview card under the text, when ready.
	preview_h     f64
	reactions     []ui.Rect
}

struct TranscriptLayout {
mut:
	width          f64
	exact          bool
	messages_left  bool
	interface_font string
	rows           []MsgRow
}

const msg_margin = 6.0
const msg_avatar_size = 30.0
const msg_avatar_gap = 8.0
const status_w = 20.0
const status_gap = 4.0
const bubble_pad_x = 10.0
const bubble_pad_y = 5.0
const message_meta_h = 20.0
const premium_badge_size = 18.0
const premium_badge_gap = 4.0
const voice_message_h = 36.0

fn (a &App) transcript_width(viewport_width f64) f64 {
	avatar_space := if a.appearance.saved.hide_chat_avatars or { true } {
		0.0
	} else {
		msg_avatar_size + msg_avatar_gap
	}
	return math.min(560.0, viewport_width - 2 * (msg_margin + avatar_space))
}

fn same_group(prev MsgItem, m MsgItem) bool {
	return prev.user_id == m.user_id && prev.user == m.user && m.time >= prev.time
		&& m.time - prev.time < 600
		&& (m.id == 0 || (prev.author_is_premium == m.author_is_premium
			&& prev.author_premium_emoji == m.author_premium_emoji))
}

fn premium_badge_space(m MsgItem) f64 {
	return if m.author_is_premium { premium_badge_size + premium_badge_gap } else { 0.0 }
}

// Keep the unchanged prefix when messages are appended or confirmed.
fn (mut layout TranscriptLayout) invalidate_from(index int) {
	if index < layout.rows.len {
		layout.rows.trim(index)
	}
}

fn (mut layout TranscriptLayout) update(msgs []MsgItem, width f64, messages_left bool, chat ChatItem, emotes map[string]bool) f64 {
	exact := volt_text_measurement_exact()
	font := app().appearance.saved.interface_font
	if width != layout.width || exact != layout.exact || messages_left != layout.messages_left
		|| font != layout.interface_font {
		layout.rows.clear()
		layout.width = width
		layout.exact = exact
		layout.messages_left = messages_left
		layout.interface_font = font
	}
	mut y := if layout.rows.len == 0 { msg_margin } else { layout.rows.last().end }
	for i in layout.rows.len .. msgs.len {
		m := msgs[i]
		starts_group := i == 0 || !same_group(msgs[i - 1], m)
		if i > 0 {
			y += if starts_group { 6.0 } else { 3.0 }
		}
		own := m.state != .received
		status_space := if own { status_gap + status_w } else { 0.0 }
		inner_limit := math.max(1.0, width - 2 * bubble_pad_x - status_space)
		right_aligned := own && !messages_left
		meta_space := if starts_group { message_meta_h } else { 0.0 }
		quote_space := if m.reply_to_id > 0 { reply_quote_h + reply_gap } else { 0.0 }
		mut inner_w := if starts_group {
			message_name_width(chat.message_name(m)) + premium_badge_space(m) +
				message_time_width(m) + 8
		} else {
			0.0
		}
		if quote_space > 0 {
			inner_w = math.max(inner_w, 210.0)
		}
		reactions := reaction_frames(m.reactions, inner_limit)
		for frame in reactions {
			inner_w = math.max(inner_w, frame.x + frame.width)
		}
		reaction_space := if reactions.len > 0 { reactions.last().y + reaction_chip_h } else { 0.0 }
		mut lines := []MessageLine{}
		mut image_w := 0.0
		mut image_h := 0.0
		mut body_h := 0.0
		if m.file.shows_inline() {
			image_w, image_h = image_display_size(m.file.width, m.file.height, inner_limit)
			if !chat.is_saved && app().images[image_key(m.chat_id, m.file.id)].status == .removed {
				image_w = math.min(inner_limit, image_max_w)
				image_h = 128.0
			} else if m.file.blurred {
				image_w = math.max(image_w, math.min(inner_limit, 122.0))
				image_h = math.max(image_h, 44.0)
			}
			image_w = math.min(image_w, inner_limit)
			inner_w = math.max(inner_w, image_w)
			body_h = image_h
		} else if m.file.inline_circle() && !m.is_deleted {
			inner_w = math.max(inner_w, math.min(236.0, inner_limit))
			body_h = math.min(236.0, inner_limit)
		} else if m.file.is_music_message() && !m.is_deleted {
			inner_w = math.max(inner_w, 228.0)
			body_h = music_message_h
		} else if m.file.is_voice_message() || m.file.is_video_message() {
			inner_w = math.max(inner_w, 208.0)
			body_h = voice_message_h
		} else {
			text_style := style(theme().text, text_size, false)
			text := display_message_text(m, app().active_language)
			text_width := math.max(1.0, inner_limit - 2)
			if m.file.id > 0 {
				lines = wrap_plain_message_text(text, text_style, text_width)
			} else {
				catalog := if m.decrypt_failed { map[string]bool{} } else { emotes }
				lines = wrap_message_text(text, text_style, text_width, m.id > 0 && !m.is_deleted, catalog)
			}
			mut line_width := 0.0
			for line in lines {
				line_width = math.max(line_width, line.width)
				body_h += line.height
			}
			inner_w = math.max(inner_w, math.ceil(line_width) + 2)
			body_h = math.max(line_h, body_h)
		}
		mut preview_url := ''
		mut preview_h := 0.0
		url := if app().link_previews_enabled { link_preview_url(m) } else { '' }
		if url != '' {
			if st := app().link_previews[url] {
				if st.status == .ready {
					preview_url = url
					preview_h = link_preview_h + link_preview_gap
					inner_w = math.max(inner_w, math.min(inner_limit, link_preview_w))
				}
			}
		}
		status := message_change_label(m)
		change_space := if status != '' { edited_message_h } else { 0.0 }
		if change_space > 0 {
			inner_w = math.max(inner_w, volt_measure_text_width(status, style(theme().dim, 10, false)) + 2)
		}
		if m.bot_keyboard.len > 0 {
			inner_w = math.max(inner_w, 285)
		}
		end := y + 2 * bubble_pad_y + meta_space + quote_space + body_h + change_space + reaction_space +
			bot_keyboard_height(m) + preview_h
		layout.rows << MsgRow{
			y:             y
			end:           end
			starts_group:  starts_group
			right_aligned: right_aligned
			body_w:        math.min(inner_limit, inner_w) + 2 * bubble_pad_x
			lines:         lines
			image_w:       image_w
			image_h:       image_h
			preview_url:   preview_url
			preview_h:     preview_h
			reactions:     reactions
		}
		y = end
	}
	return y + msg_margin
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
	for end < rows.len && rows[end].y < bottom {
		end++
	}
	return lo, end
}

fn scroll_extent(height f64) ui.Element {
	return ui.view('', ui.rect(0, 0, 0, height), ui.BoxStyle{ transparent: true }, [])
}

// image_message draws an image message: the local copy once there is one,
// otherwise a box saying what is happening. A failed one retries on tap.
fn image_message(mut a App, m MsgItem, frame ui.Rect) ui.Element {
	if m.file.blurred && !a.revealed_images[m.file.id] {
		return ui.button('image_reveal:${m.file.id}', tr('Reveal image'), frame, box(theme().panel, 8),
			centered(theme().accent, 13, true))
	}
	st := image_state(mut a, m.chat_id, m.file)
	if st.status == .ready {
		// Shown in the open chat: this device now keeps the image, so an
		// ephemeral one may be erased from the server.
		if m.file.ephemeral && !st.acked && a.screen == .chat && !a.media.open && a.chat.id == m.chat_id {
			ack_image(mut a, m.chat_id, m.file.id)
		}
		thumbnail := ui.button_view('image:${m.id}', frame, box(theme().panel, 8), [
			ui.Element{
				...ui.image('', st.path, ui.rect(0, 0, frame.width, frame.height))
				box:                 box(theme().panel, 8)
				accessibility_label: m.file.name
			},
		])
		return ui.with_action(thumbnail, 'image_open:${image_key(m.chat_id, m.file.id)}')
	}
	if st.status == .removed && !a.chat.is_saved {
		return image_recovery_placeholder(m, frame, st)
	}
	note := match st.status {
		.loading { tr('Loading image…') }
		.removed { tr('Image no longer available') }
		else { tr('Could not load image. Tap to retry.') }
	}
	inner := [
		label(note, ui.rect(8, 0, frame.width - 16, frame.height), ui.TextStyle{
			color:  theme().dim
			size:   13
			align:  .center
			valign: .middle
			lines:  3
		}),
	]
	if st.status == .failed {
		return ui.button_view('image_retry:${m.chat_id}:${m.file.id}', frame, box(theme().panel, 8),
			inner)
	}
	return ui.view('', frame, box(theme().panel, 8), inner)
}

fn image_recovery_placeholder(m MsgItem, frame ui.Rect, st ImageState) ui.Element {
	width := frame.width - 16
	button_color := if st.recovering { theme().dim } else { theme().accent }
	mut children := [
		label(tr('Image was delivered and removed from the server. No copy on this device.'),
			ui.rect(8, 4, width, 50), ui.TextStyle{ ...centered(theme().dim, 13, false), lines: 3 }),
		ui.Element{
			...ui.button('image_recover:${m.chat_id}:${m.file.id}', tr('Download image to this device'),
				ui.rect(8, 55, width, 38), box(theme().input, 8),
				ui.TextStyle{ ...centered(button_color, 13, false), lines: 2 })
			enabled: !st.recovering
		},
	]
	if st.recovering || st.error != '' {
		status := if st.recovering { 'Waiting for a device with a copy…' } else { st.error }
		children << label(tr(status), ui.rect(8, 94, width, 30),
			ui.TextStyle{ ...centered(theme().dim, 12, false), lines: 2 })
	}
	return ui.view('', frame, box(theme().panel, 8), children)
}

// Use the same path as the read receipt in static/chat.js.
fn read_status(frame ui.Rect) ui.Element {
	icon := ui.rect(frame.width - 16, (frame.height - 11) / 2, 16, 11)
	$if android {
		return ui.Element{
			...ui.view('', frame, ui.BoxStyle{ transparent: true }, [
				ui.Element{
					...ui.image('', 'drawable:volt_status_read', icon)
					text_style: style(theme().accent, 11, false)
				},
			])
			accessibility_label: tr('Read')
		}
	}
	return ui.Element{
		...ui.shape('', ui.rect(frame.x + icon.x, frame.y + icon.y, icon.width, icon.height), [
			ui.path_move_to(1, 5.8),
			ui.path_line_to(4, 8.8),
			ui.path_line_to(11, 1.8),
			ui.path_move_to(7.4, 8.6),
			ui.path_line_to(7.6, 8.8),
			ui.path_line_to(14.6, 1.8),
		], ui.ShapeStyle{
			stroke:       theme().accent
			stroke_width: 1.6
			line_cap:     .round
			line_join:    .round
		})
		accessibility_label: tr('Read')
	}
}

// send_status marks the delivery or read state of an outgoing message.
fn send_status(a &App, m MsgItem, frame ui.Rect) ui.Element {
	if m.state == .failed {
		return ui.Element{
			...ui.button('retry_status:${m.client_id}', '!', frame, ui.BoxStyle{ transparent: true },
				ui.TextStyle{ color: theme().danger, size: 11, align: .right })
			action_id:           'resend:${m.client_id}'
			accessibility_label: tr('Send failed')
		}
	}
	if m.state == .sent && m.id > 0 && m.id <= a.read_up_to {
		return read_status(frame)
	}
	text, name := if m.state == .pending { '◷', tr('Sending') } else { '✓', tr('Sent') }
	return ui.Element{
		...label(text, frame, ui.TextStyle{ color: theme().dim, size: 11, align: .right })
		accessibility_label: name
	}
}

fn (chat ChatItem) message_name(m MsgItem) string {
	if chat.contact_user_id > 0 && chat.contact_user_id == m.user_id && chat.contact_nickname != '' {
		return chat.contact_nickname
	}
	return if m.author_display_name == '' {
		m.user.trim_string_left('tg ')
	} else {
		m.author_display_name
	}
}

fn message_name_width(name string) f64 {
	return math.ceil(volt_measure_text_width(name, style(theme().text, 13, true)))
}

fn message_time_width(m MsgItem) f64 {
	return math.ceil(volt_measure_text_width(clock_time(m.time), style(theme().dim, 10, false)))
}

fn premium_badge(emoji string, emotes map[string]bool, frame ui.Rect) ui.Element {
	mut glyph := emoji
	if emoji.starts_with(':') && emoji.ends_with(':') && emoji.len > 2 {
		name := emoji[1..emoji.len - 1]
		if emotes[name] {
			return ui.Element{
				...ui.image('', 'asset:emotes/${name}.webp', frame)
				accessibility_label: tr('Premium')
			}
		}
		glyph = ''
	}
	return ui.Element{
		...label(if glyph == '' { '★' } else { glyph }, frame, ui.TextStyle{
			color: theme().star
			size:  13
			align: .center
			lines: 1
		})
		accessibility_label: tr('Premium')
	}
}

fn message_bubble(mut a App, m MsgItem, row MsgRow, key string, x f64, y f64, show_image bool) ui.Element {
	own := m.state != .received
	w := row.body_w - 2 * bubble_pad_x
	mut ty := bubble_pad_y
	mut content := []ui.Element{}
	if row.starts_group {
		name := a.chat.message_name(m)
		badge_space := premium_badge_space(m)
		time_w := math.min(message_time_width(m) + 2, math.max(0.0, (w - badge_space) / 2))
		name_w := math.max(0.0, math.min(message_name_width(name) + 2,
			w - badge_space - time_w - 8))
		content << label(name, ui.rect(bubble_pad_x, ty, name_w, 18),
			style(avatar_foregrounds[avatar_tone(m.user)], 13, true))
		if m.author_is_premium {
			content << premium_badge(m.author_premium_emoji, a.emotes,
				ui.rect(bubble_pad_x + name_w + premium_badge_gap, ty, premium_badge_size,
					premium_badge_size))
		}
		content << label(clock_time(m.time), ui.rect(bubble_pad_x + name_w + badge_space + 6,
			ty, time_w, 18), style(theme().dim, 10, false))
		ty += message_meta_h
	}
	if m.reply_to_id > 0 {
		content << reply_quote(mut a, 'quote:${key}', if m.reply_to_id == a.chat.thread_id {
			0
		} else {
			m.reply_to_id
		}, reply_source(a, m.reply_to_id),
			bubble_pad_x, ty, w)
		ty += reply_quote_h + reply_gap
	}
	if row.image_h > 0 {
		if show_image {
			content << image_message(mut a, m, ui.rect(bubble_pad_x, ty, row.image_w, row.image_h))
		}
		ty += row.image_h
	} else if m.file.inline_circle() && !m.is_deleted {
		side := math.min(236.0, w)
		if show_image {
			content << circle_message(mut a, m, ui.rect(bubble_pad_x, ty, side, side))
		}
		ty += side
	} else if m.file.is_music_message() && !m.is_deleted {
		content << music_message_button(mut a, m, ui.rect(bubble_pad_x, ty, w, music_message_h))
		ty += music_message_h
	} else if m.file.is_voice_message() || m.file.is_video_message() {
		frame := ui.rect(bubble_pad_x, ty, w, voice_message_h)
		content << if m.file.is_video_message() {
			video_attachment_button(mut a, m, frame)
		} else {
			voice_message_button(a, m, frame)
		}
		ty += voice_message_h
	} else {
		text_color := if m.state == .failed { theme().dim } else { theme().text }
		mut quote_y := 0.0
		for i, line in row.lines {
			indent := if line.quoted { message_quote_indent } else { 0.0 }
			if line.quoted && (i == 0 || !row.lines[i - 1].quoted) {
				quote_y = ty
			}
			if line.code_block {
				if line.code_block_height > 0 {
					content << ui.view('', ui.rect(bubble_pad_x + indent, ty, w - indent,
						line.code_block_height), bordered_box(theme().panel, 6, theme().line), [])
				}
				content << message_line_elements(line, '${key}:${i}', ui.rect(bubble_pad_x + indent + message_code_padding, ty,
					w - indent - 2 * message_code_padding, line.height),
					message_text_style(style(text_color, text_size, false), message_code))
			} else if line.text != '' {
				content << message_line_elements(line, '${key}:${i}', ui.rect(bubble_pad_x + indent,
					ty, w - indent, line.height), style(text_color, text_size, false))
			}
			ty += line.height
			if line.quoted && (i + 1 == row.lines.len || !row.lines[i + 1].quoted) {
				content << ui.view('', ui.rect(bubble_pad_x, quote_y, 3, ty - quote_y),
					box(theme().dim, 1.5), [])
			}
		}
		if row.lines.len == 0 {
			ty += line_h
		}
		if row.preview_h > 0 {
			content << link_preview_card(mut a, key, row.preview_url, ui.rect(bubble_pad_x, ty,
				math.min(w, link_preview_w), link_preview_h))
			ty += row.preview_h
		} else if a.link_previews_enabled {
			url := link_preview_url(m)
			if url != '' {
				// Fetch only once the message is on screen.
				link_preview(mut a, url)
			}
		}
	}
	change_label := message_change_label(m)
	if change_label != '' {
		content << label(change_label, ui.rect(bubble_pad_x, ty, w, edited_message_h),
			style(theme().dim, 10, false))
		ty += edited_message_h
	}
	for i, frame in row.reactions {
		content << reaction_chip(m, m.reactions[i], a.user_id,
			ui.rect(bubble_pad_x + frame.x, ty + frame.y, frame.width, frame.height))
	}
	if row.reactions.len > 0 { ty += row.reactions.last().y + reaction_chip_h }
	content << bot_keyboard_buttons(a, m, bubble_pad_x, ty, w)
	frame := ui.rect(x, y, row.body_w, row.end - row.y)
	bg := if m.is_deleted {
		deleted_message_box()
	} else if m.file.inline_circle() && m.id != a.media.highlight_id {
		ui.BoxStyle{ transparent: true }
	} else {
		message_bubble_style(own, a.appearance.saved.bubble_transparency,
			m.id > 0 && m.id == a.media.highlight_id)
	}
	if m.state == .failed {
		return ui.Element{
			...ui.button_view('resend:${m.client_id}', frame, bg, content)
			accessibility_label: tr('Retry sending {message}').replace('{message}', m.text)
		}
	}
	if m.id > 0 && (!m.is_deleted || has_thread_action(a, m)) {
		return ui.Element{
			...ui.view_with_long_press('bubble:${key}', frame, bg, content)
			action_id:       'message_actions:${m.id}'
			// Swiping right replies, swiping left goes back (swipe_actions.v).
			swipe_left:      true
			button_behavior: $if !android && !ios && !ui_custom_rendering ? { true } $else { false }
		}
	}
	return ui.view('bubble:${key}', frame, bg, content)
}

// pinned_bar shows the latest pin; tapping cycles to the previous one.
fn pinned_bar(a &App, b ui.Rect, y f64) ui.Element {
	pin := a.chat_pins.items[a.chat_pins.index]
	_, preview := reply_preview(a.chat, pin)
	text := if preview == '' { tr('Pinned message') } else { preview }
	width := b.width - 2 * pad
	text_w := math.max(1.0, width - 84)
	return ui.view('pinned_bar', ui.rect(pad, y, width, 32), bordered_box(theme().input, 16, theme().line),
		[
		ui.Element{
			...ui.button('open_pinned_messages', '📌', ui.rect(0, 0, 40, 32), ui.BoxStyle{
				transparent: true
			}, centered(theme().accent, 15, false))
			accessibility_label: tr('Pinned messages')
		},
		ui.Element{
			...ui.button_view('pinned_jump', ui.rect(40, 0, text_w, 32), ui.BoxStyle{
				transparent: true
			}, [
				label(text, ui.rect(0, 0, text_w, 32), style(theme().text, 13, false)),
			])
			accessibility_label: tr('Show pinned message')
		},
		icon_button('pinned_hide', tr('Hide pinned message'), 'close', '×', ui.rect(40 + text_w,
			0, 44, 32), ui.BoxStyle{ transparent: true }, theme().dim, 18, true),
	])
}

fn chat_screen(mut a App, b ui.Rect, top f64) []ui.Element {
	mut out := []ui.Element{}
	in_thread := a.chat.thread_id > 0
	if !in_thread {
		load_chat_pins(mut a)
	}
	chat_name := if a.chat.server_id > 0 { '# ${a.chat.name}' } else { a.chat.display_name() }
	title := if in_thread { tr('Thread') } else { chat_name }
	subtitle := if in_thread {
		''
	} else if a.chat.read_only {
		tr('Read-only channel')
	} else if a.chat.bridged {
		tr('Bridged chat')
	} else if a.chat.bot_id > 0 {
		tr('Messages are shared with this bot')
	} else if a.chat.is_dm {
		tr('End-to-end encrypted')
	} else if a.chat.private {
		tr('Group chat')
	} else {
		tr('Text channel')
	}
	can_call := a.call.phase == .idle && platform_voice_supported() && a.chat.can_call && !in_thread
	panel_bg := chat_panel_color(a.appearance.saved.color)
	out << ui.Element{
		...page_header(b.width, top, title, subtitle, true, !in_thread, can_call,
			!in_thread && a.chat.contact_user_id > 0, !in_thread && !a.chat.read_only && a.chat.bot_id == 0)
		box: box(panel_bg, 0)
	}
	bottom := a.bottom_inset
	status := if a.media.jump_id > 0 {
		tr('Finding message…')
	} else if a.photo_pick.request != 0 && a.photo_pick.chat_id == a.chat.id {
		tr('Preparing attachment…')
	} else if in_thread && a.thread_root.is_deleted {
		tr('Thread closed')
	} else {
		error_text(a.status)
	}
	status_h := if status != '' { 28.0 } else { 0.0 }
	reply_h := if a.reply_to_id > 0 { reply_quote_h + 2 * reply_gap } else { 0.0 }
	root_h := if in_thread { reply_quote_h + 2 * reply_gap } else { 0.0 }
	pins_h := if in_thread || a.chat_pins.items.len == 0 || a.chat_pins.hidden { 0.0 } else { 40.0 }
	list_y := top + header_h + root_h + pins_h
	if in_thread {
		out << reply_quote(mut a, 'thread_root', 0, a.thread_root, pad,
			top + header_h + reply_gap, b.width - 2 * pad,
			show_deleted: a.is_admin
		)
	}
	if !in_thread && a.chat_pins.items.len > 0 && !a.chat_pins.hidden {
		out << pinned_bar(a, b, top + header_h + 4)
	}
	can_send := thread_can_send(a)
	bar_w := b.width - 2 * pad
	photo := a.chat.bot_id == 0 && platform_has_photo_picker()
	music := music_share_available(a.chat)
	paste := clipboard_image(mut a)
	action_w := composer_button_h
	field_x := composer_pad + (if photo { action_w } else { 0.0 }) +
		(if paste { action_w } else { 0.0 }) + (if music { action_w } else { 0.0 })
	mic := a.call.phase == .idle && a.chat.bot_id == 0 && voice_media_available()
	stickers := sticker_picker_available(a)
	field_w := bar_w - field_x - action_w - composer_pad - if stickers {
		action_w
	} else {
		0.0
	}
	sticker_h := if a.sticker_picker && can_send { sticker_picker_h + 8 } else { 0.0 }
	typing := typing_label(a)
	typing_h := 20.0
	available_h := b.height - list_y - bottom - status_h - reply_h - typing_h - 20
	previous_field_h := a.composer_layout.height
	field, field_h := chat_composer(mut a, if in_thread {
		tr('Write a thread reply')
	} else {
		tr('Message {name}').replace('{name}', title)
	}, field_x, field_w,
		available_h - 2 * composer_pad)
	composer_h := if can_send { field_h + 2 * composer_pad } else { 0.0 }
	list_h := math.max(0.0, available_h - composer_h - sticker_h)
	a.media.viewport_h = list_h
	width := a.transcript_width(b.width)
	content_h := a.transcript_layout.update(a.msgs, width, a.mobile_messages_left, a.chat, a.emotes)
	offset := if a.has_more { older_h } else { 0.0 }
	transcript_id := 'transcript_${a.chat.id}_${a.transcript_gen}'
	old_scroll := volt_scroll_offset(transcript_id)
	added_height := field_h - previous_field_h
	if added_height > 0 && previous_field_h > 0
		&& old_scroll + list_h + added_height >= content_h + offset - 2 * line_h {
		// Keep the newest messages visible when the area below the list grows.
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
	if a.media.scroll_id > 0 {
		i := message_index(a.msgs, a.media.scroll_id)
		if i < a.msgs.len && a.msgs[i].id == a.media.scroll_id {
			row := a.transcript_layout.rows[i]
			a.scroll_target = math.max(0.0, offset + row.y - math.max(0.0, (list_h - (row.end - row.y)) / 2))
			a.scroll_builds = 2
		}
		a.media.scroll_id = 0
	}
	if a.scroll_builds > 0 {
		volt_scroll_to_offset(transcript_id, a.scroll_target)
		scroll = if a.media.highlight_id > 0 {
			a.scroll_target
		} else {
			volt_scroll_offset(transcript_id)
		}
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
	mut children := []ui.Element{}
	mut first_row := 0
	mut end := a.msgs.len
	$if android || (macos && ui_custom_rendering ?) {
		scroll = math.clamp(scroll, 0.0, math.max(0.0, content_h + offset - list_h))
		first_row, end = transcript_range(a.transcript_layout.rows, scroll - offset, list_h)
		// Keep the same full scroll range when only the visible rows are mounted.
		children << scroll_extent(content_h + offset)
	}
	if a.has_more && first_row == 0 {
		children << ui.button('older', if a.loading_older || a.media.jump_id > 0 {
			tr('Loading…')
		} else {
			tr('Load earlier messages')
		}, ui.rect(pad, 8, b.width - 2 * pad, 36), box(theme().panel, 8), centered(theme().accent,
			14, false))
	}
	show_avatars := !(a.appearance.saved.hide_chat_avatars or { true })
	left_edge := (b.width - width) / 2
	right_edge := b.width - left_edge
	for i in first_row .. end {
		m := a.msgs[i]
		row := a.transcript_layout.rows[i]
		y := row.y + offset
		x := if row.right_aligned {
			right_edge - row.body_w - status_gap - status_w
		} else {
			left_edge
		}
		if show_avatars && row.starts_group {
			avatar_x := if row.right_aligned {
				right_edge + msg_avatar_gap
			} else {
				left_edge - msg_avatar_gap - msg_avatar_size
			}
			children << avatar(a.chat.message_name(m), avatar_x, y, msg_avatar_size, false,
				avatar_path(mut a, m.user_id))
		}
		show_image := $if android {
			a.image_viewer.path == '' && y + row.end - row.y > scroll - 24 && y < scroll + list_h + 24
		} $else {
			true
		}
		key := if m.id > 0 { m.id.str() } else { m.client_id }
		children << message_bubble(mut a, m, row, key, x, y, show_image)
		if m.state != .received {
			children << send_status(a, m, ui.rect(x + row.body_w + status_gap,
				row.end + offset - bubble_pad_y - line_h, status_w, line_h))
		}
	}
	if a.msgs.len == 0 {
		children << empty_note(if a.loading_older {
			tr('Loading…')
		} else if in_thread {
			tr('No thread replies yet')
		} else {
			tr('No messages yet. Say hi!')
		},
			32, b.width)
	}
	transcript_frame := ui.rect(0, list_y, b.width, list_h)
	has_wallpaper := a.wallpaper.active.path != '' && list_h > 0
	if has_wallpaper {
		out << wallpaper_view('transcript_wallpaper', transcript_frame, a.wallpaper.active, true, panel_bg)
	}
	out << ui.Element{
		...ui.scroll(transcript_id, transcript_frame, panel_bg, children)
		box:     ui.BoxStyle{ bg: panel_bg, transparent: has_wallpaper }
		enabled: a.image_viewer.path == '' && !a.media.open
	}
	mut y := list_y + list_h
	if status_h > 0 {
		out << ui.view('status', ui.rect(0, y, b.width, status_h), box(theme().panel, 0), [
			label(status, ui.rect(pad, 5, b.width - 2 * pad, 18), style(if a.media.jump_id > 0 {
				theme().dim
			} else {
				theme().danger
			}, 13, false)),
		])
		y += status_h
	}
	if typing != '' {
		out << ui.label('chat_typing', typing, ui.rect(pad, y, bar_w, typing_h), style(theme().dim,
			12, false))
	}
	y += typing_h
	if !can_send {
		return out
	}
	if sticker_h > 0 {
		out << sticker_picker(a, ui.rect(pad, y + 8, bar_w, sticker_picker_h))
		y += sticker_h
	}
	if reply_h > 0 {
		thread_w := if in_thread { 0.0 } else { 96.0 }
		out << reply_quote(mut a, 'reply_draft', 0, reply_source(a, a.reply_to_id), pad, y + reply_gap,
			bar_w - action_w - thread_w - 4)
		if !in_thread {
			out << ui.button('thread:${a.reply_to_id}', tr('Start thread'), ui.rect(b.width - pad - action_w - thread_w,
				y + reply_gap, thread_w, action_w), box(theme().panel, 8), centered(theme().accent, 12, true))
		}
		out << icon_button('cancel_reply', tr('Cancel reply'), 'close', '×', ui.rect(b.width - pad - action_w,
			y + reply_gap, action_w, action_w), ui.BoxStyle{ transparent: true, radius: 9 },
			theme().dim, 18, true)
		y += reply_h
	}
	button_y := composer_pad + field_h - composer_button_h
	action_bg := ui.BoxStyle{ transparent: true, radius: 9 }
	mut bar := [field]
	send_frame := ui.rect(bar_w - action_w - composer_pad, button_y, action_w, action_w)
	if mic && photo && a.composer_seed == '' && volt_text('composer') == '' {
		bar << icon_button('record_message', if a.video_mode { tr('Record video message') } else { tr('Record voice message') },
			if a.video_mode { 'video' } else { 'mic' }, if a.video_mode { '📹' } else { '🎙' },
			send_frame, box(theme().outgoing, action_w / 2), theme().accent, 21, a.photo_pick.request == 0)
	} else {
		bar << icon_button('send', tr('Send message'), 'send', '↑', send_frame,
			box(theme().outgoing, 9), theme().accent, 20, true)
	}
	if stickers {
		sticker_x := bar_w - 2 * action_w - composer_pad
		picking := a.sticker_picker
		bar << icon_button('toggle_stickers', tr('Stickers'), 'sticker', '☺', ui.rect(sticker_x,
			button_y, action_w, action_w), if picking { box(theme().outgoing, 9) } else { action_bg },
			if picking { theme().accent } else { theme().dim }, 20, true)
	}
	if photo {
		picking := a.photo_pick.request != 0
		bar << icon_button('pick_photo', tr('Choose photo or video'), 'photo', '+',
			ui.rect(composer_pad, button_y, action_w, action_w), action_bg,
			if picking { theme().line } else { theme().dim }, 20, !picking)
	}
	if music {
		bar << icon_button('open_music', tr('Share music'), '', '♫',
			ui.rect(field_x - action_w, button_y, action_w, action_w), action_bg, theme().dim, 20, true)
	}
	if paste {
		paste_x := composer_pad + if photo { action_w } else { 0.0 }
		bar << icon_button('paste_image', tr('Paste image'), 'paste', '▤',
			ui.rect(paste_x, button_y, action_w, action_w), action_bg, theme().dim, 20, true)
	}
	out << ui.view('composer_bar', ui.rect(pad, y + 8, bar_w, composer_h), field_box(), bar)
	return out
}

// ── Settings ──────────────────────────────────────────────────────

// The Android switch that draws emoji with the nice emoji pack.
fn nice_emoji_setting(frame ui.Rect) ui.Element {
	state := platform_nice_emoji_state()
	title := tr('Use nice emoji')
	status := match true {
		state == nice_emoji_failed { tr('Could not download the emoji. Try again.') }
		state >= 0 && state < nice_emoji_ready { tr('Downloading emoji…') + ' ${state}%' }
		else { '' }
	}
	height := if status == '' { 48.0 } else { 64.0 }
	title_frame := if status == '' {
		ui.rect(14, 0, frame.width - 88, 48)
	} else {
		ui.rect(14, 8, frame.width - 88, 24)
	}
	status_color := if state == nice_emoji_failed { theme().danger } else { theme().dim }
	mut children := [
		label(title, title_frame, ui.TextStyle{
			color:  theme().text
			size:   15
			lines:  1
			valign: .middle
		}),
		ui.switch_control(ui.SwitchConfig{
			id:                  'nice_emoji'
			frame:               ui.rect(frame.width - 70, 0, 60, height)
			active:              state >= 0
			accessibility_label: title
			style:               ui.SwitchStyle{ active_track_color: theme().accent }
		}),
	]
	if status != '' {
		children << label(status, ui.rect(14, 32, frame.width - 88, 22), style(status_color, 12,
			false))
	}
	return ui.view('', ui.rect(frame.x, frame.y, frame.width, height), bordered_box(theme().panel, 10,
		theme().line), children)
}

fn settings_switch(id string, title string, y f64, row_width f64, active bool, enabled bool) ui.Element {
	return ui.view('', ui.rect(pad, y, row_width, 48), bordered_box(theme().panel, 10, theme().line), [
		label(title, ui.rect(14, 0, row_width - 88, 48), ui.TextStyle{
			color:  theme().text
			size:   15
			lines:  2
			valign: .middle
		}),
		ui.switch_control(ui.SwitchConfig{
			id:                  id
			frame:               ui.rect(row_width - 70, 0, 60, 48)
			active:              active
			enabled:             enabled
			accessibility_label: title
			style:               ui.SwitchStyle{ active_track_color: theme().accent }
		}),
	])
}

fn settings_screen(mut a App, b ui.Rect, top f64) []ui.Element {
	mut content := []ui.Element{}
	row_width := b.width - 2 * pad
	content << ui.view('settings_profile', ui.rect(pad, 16, row_width, 72),
		bordered_box(theme().panel, 12, theme().line), [
			avatar(a.visible_name(), 14, 14, 44, false, avatar_path(mut a, a.user_id)),
			label(a.visible_name(), ui.rect(70, 12, row_width - 84, 24), style(theme().text, 16, true)),
			label(tr('Direct messages are end-to-end encrypted'), ui.rect(70, 34, row_width - 84, 34),
				ui.TextStyle{ color: theme().dim, size: 12, lines: 2 }),
		])
	name_setting := display_name_setting(a, ui.rect(pad, 104, row_width, 0))
	content << name_setting
	language_y := name_setting.frame.y + name_setting.frame.height + 16
	language := language_setting(a, ui.rect(pad, language_y, row_width, 0))
	content << language
	mut appearance_y := language_y + language.frame.height + 20
	$if android || ios {
		video_settings := circle_settings_view(a, ui.rect(pad, appearance_y, row_width, 0))
		content << video_settings
		appearance_y += video_settings.frame.height + 12
	}
	content << label(tr('APPEARANCE'), ui.rect(pad, appearance_y, row_width, 18), style(theme().dim, 11, true))
	mut y := appearance_y + 23
	content << settings_switch('dark_theme', tr('Dark theme'), y, row_width, a.dark_theme, true)
	y += 56
	if a.theme_save_failed {
		content << label(tr('Could not save theme'), ui.rect(pad + 14, y, row_width - 28, 34),
			ui.TextStyle{ color: theme().danger, size: 13, lines: 2 })
		y += 40
	}
	content << settings_switch('mobile_messages_left', tr('Show my messages on the left'), y,
		row_width, a.mobile_messages_left, !a.alignment_busy)
	y += 56
	previews_label := tr('Show link previews')
	content << ui.view('', ui.rect(pad, y, row_width, 64), bordered_box(theme().panel, 10, theme().line), [
		label(previews_label, ui.rect(14, 8, row_width - 88, 22), style(theme().text, 15, false)),
		label(tr('Linked sites see your IP address'), ui.rect(14, 32, row_width - 88, 22),
			ui.TextStyle{ color: theme().dim, size: 12, lines: 1 }),
		ui.switch_control(ui.SwitchConfig{
			id:                  'link_previews_enabled'
			frame:               ui.rect(row_width - 70, 0, 60, 64)
			active:              a.link_previews_enabled
			accessibility_label: previews_label
			style:               ui.SwitchStyle{ active_track_color: theme().accent }
		}),
	])
	y += 72
	if a.alignment_error != '' {
		content << label(error_text(a.alignment_error), ui.rect(pad + 14, y, row_width - 28, 34),
			ui.TextStyle{ color: theme().danger, size: 13, lines: 2 })
		y += 40
	}
	$if android {
		emoji := nice_emoji_setting(ui.rect(pad, y, row_width, 0))
		content << emoji
		y += emoji.frame.height + 8
	}
	$if android || ios {
		wallpaper := wallpaper_setting(a, ui.rect(pad, y, row_width, 0))
		content << wallpaper
		y += wallpaper.frame.height + 8
	}
	appearance := appearance_setting(a, ui.rect(pad, y, row_width, 0))
	content << appearance
	y += appearance.frame.height + 8
	content << ui.button('open_sticker_packs', tr('Sticker packs') + '  ›', ui.rect(pad, y, row_width,
		48), bordered_box(theme().panel, 10, theme().line), centered(theme().text, 15, false))
	y += 56
	content << ui.button('open_storage', tr('Storage') + '  ›', ui.rect(pad, y, row_width, 48),
		bordered_box(theme().panel, 10, theme().line), centered(theme().text, 15, false))
	y += 56
	rows := [
		[tr('Server'), base_url.all_after('://')],
		[tr('Version'), platform_app_version()],
	]
	for r in rows {
		content << ui.view('', ui.rect(pad, y, row_width, 48), bordered_box(theme().panel, 10, theme().line), [
			label(r[0], ui.rect(14, 14, 120, 20), style(theme().dim, 15, false)),
			label(r[1], ui.rect(134, 14, b.width - 2 * pad - 148, 20), ui.TextStyle{
				color: theme().text
				size:  15
				align: .right
			}),
		])
		y += 56
	}
	if platform_has_notifications() {
		content << ui.button('notification_settings', tr('Notifications') + '  ›', ui.rect(pad, y, row_width,
			48), bordered_box(theme().panel, 10, theme().line), centered(theme().text, 15, false))
		y += 56
		content << ui.button('battery_settings', tr('Battery optimization') + '  ›', ui.rect(pad, y, row_width,
			48), bordered_box(theme().panel, 10, theme().line), centered(theme().text, 15, false))
		y += 56
	}
	y += 16
	content << ui.button('logout', tr('Sign out'), ui.rect(pad, y, row_width, 48), box(theme().panel,
		10), centered(theme().danger, 16, true))
	list_y := top + header_h
	return [
		page_header(b.width, top, tr('Settings'), '', true, false, false, false, false),
		ui.scroll('settings_scroll', ui.rect(0, list_y, b.width,
			math.max(0.0, b.height - list_y - a.bottom_inset)), theme().bg, content),
	]
}
