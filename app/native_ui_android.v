// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import json2
import math
import ui

#include "@DIR/native_ui_android.h"

fn C.volt_ui_tree(data &u8, len int)
fn C.volt_ui_text(id &char, len &int) &u8
fn C.volt_ui_take_share(len &int) &u8
fn C.volt_ui_set_text(id &char, text &char)
fn C.volt_ui_focus(id &char)
fn C.volt_ui_scroll_offset(id &char) f64
fn C.volt_ui_scroll_to(id &char, offset f64)
fn C.volt_ui_measure(text &char, size f64, family &char, flags int) f64
fn C.volt_ui_timer(id u64, ms i64)
fn C.volt_wake()
fn C.closure__closure_try_destroy(callback voidptr)

// V's closure runtime owns captured data until the callback is released.
// Ordinary function pointers are left alone by the runtime.
fn android_release_callback(callback voidptr) {
	C.closure__closure_try_destroy(callback)
}

__global (
	android_files_dir string
	android_version   string
	android_bounds    ui.Rect
	android_timers    map[u64]ui.TimerFn
	android_timer_id  u64
	android_widths    map[string]f64
	android_pull      map[string]AndroidPullRefresh // scrolls set up by volt_pull_refresh
)

struct AndroidPullRefresh {
	action     string
	refreshing bool
}

struct AndroidStop {
	color    u32
	opacity  f64
	position f64
}

struct AndroidSlider {
	min   f64
	max   f64
	step  f64
	value f64
	track u32
	fill  u32
	thumb u32
}

struct AndroidNode {
	parent      int
	kind        string
	id          string
	key         string
	action      string
	submit      string
	name        string
	x           f64
	y           f64
	width       f64
	height      f64
	bg          u32
	radius      f64
	opacity     f64
	transparent bool
	border      u32
	edges       []f64
	angle       f64
	stops       []AndroidStop
	color       u32
	size        f64
	align       int
	valign      int
	lines       int
	font        string
	flags       int
	text        string
	hint        string
	hint_color  u32
	path        string
	enabled     bool
	press       bool
	swipe       bool
	long_action string
	secure      bool
	autocorrect bool
	padding     f64
	checked     bool
	tint        u32
	slider      ?AndroidSlider
	refresh     string
	refreshing  bool
}

fn append_android_node(mut nodes []AndroidNode, el ui.Element, parent int, index int, parent_long_action string) {
	if el.hidden {
		return
	}
	node := nodes.len
	b := el.box
	t := el.text_style
	action := if el.action_id != '' { el.action_id } else { el.id }
	press := el.clickable || el.button_behavior
	// A nested button receives its own touch while sharing the bubble's long press.
	long_action := if el.long_press { action } else { parent_long_action }
	pull := if el.kind == .scroll {
		android_pull[el.id] or { AndroidPullRefresh{} }
	} else {
		AndroidPullRefresh{}
	}
	nodes << AndroidNode{
		parent:      parent
		kind:        el.kind.str()
		id:          el.id
		key:         if el.key != '' {
			el.key
		} else if el.id != '' {
			el.id
		} else {
			index.str()
		}
		action:      action
		submit:      el.submit_id
		name:        el.accessibility_label
		x:           el.frame.x
		y:           el.frame.y
		width:       el.frame.width
		height:      el.frame.height
		bg:          b.bg
		radius:      b.radius
		opacity:     b.opacity
		transparent: b.transparent || el.kind == .label
		border:      b.border_color
		edges:       [b.border_left, b.border_top, b.border_right, b.border_bottom]
		angle:       b.gradient.angle
		stops:       b.gradient.stops.map(AndroidStop{ color: it.color, opacity: it.opacity, position: it.position })
		color:       t.color
		size:        t.size
		align:       int(t.align)
		valign:      int(t.valign)
		lines:       t.lines
		font:        t.font_family
		flags:       android_font_flags(t)
		text:        el.text
		hint:        el.placeholder
		hint_color:  theme().dim
		path:        el.image_path
		enabled:     el.enabled
		press:       press
		swipe:       el.swipe_left
		long_action: if el.long_press || press || el.kind == .button || el.image_path.starts_with('circle:') { long_action } else { '' }
		secure:      el.secure
		autocorrect: el.autocorrect
		padding:     el.padding_left
		checked:     el.checked
		tint:        el.switch_style.active_track_color
		slider:      if el.kind == .slider {
			?AndroidSlider(AndroidSlider{
				min:   el.min_value
				max:   el.max_value
				step:  el.step
				value: el.value
				track: el.slider_style.track_color
				fill:  el.slider_style.value_track_color
				thumb: el.slider_style.thumb_color
			})
		} else {
			none
		}
		refresh:     pull.action
		refreshing:  pull.refreshing
	}
	for i, child in el.children {
		append_android_node(mut nodes, child, node, i, long_action)
	}
}

@[export: 'volt_ui_start']
fn android_ui_start(dir &char, version &char, emote_files &char, emoji_text &char, emoji_len int) {
	android_files_dir = unsafe { cstring_to_vstring(dir) }
	android_version = unsafe { cstring_to_vstring(version) }
	if emoji_len > 0 {
		android_emoji_shortcodes = unsafe { tos(&u8(emoji_text), emoji_len).clone() }
	}
	mut a := app()
	for file in unsafe { cstring_to_vstring(emote_files) }.split_into_lines() {
		if file.ends_with('.webp') {
			a.emotes[file.trim_string_right('.webp')] = true
		}
	}
	if a.started && a.language == .automatic {
		a.active_language = effective_interface_language(a.language)
		a.transcript_layout.invalidate_from(0)
	}
	C.volt_android_set_back_enabled(if a.back_enabled { 1 } else { 0 })
}

@[export: 'volt_ui_render']
fn android_ui_render(width f64, height f64) {
	mut a := app()
	if android_bounds.height > height && android_bounds.width == width && a.screen == .chat {
		a.scroll_bottom = 2
	}
	android_bounds = ui.rect(0, 0, width, height)
	mut nodes := []AndroidNode{cap: 128}
	append_android_node(mut nodes, build(), -1, 0, '')
	tree := json2.encode(nodes)
	C.volt_ui_tree(tree.str, tree.len)
	// The destination's composer exists only after its first view tree mounts.
	if a.screen == .chat && a.composer_seed != '' {
		volt_set_text('composer', a.composer_seed)
		a.composer_seed = ''
	}
}

@[export: 'volt_ui_drain_inbox']
fn android_ui_drain_inbox() {
	mut a := app()
	drain_inbox(mut a)
	voice_media_events(mut a)
}

@[export: 'volt_ui_event']
fn android_ui_event(data &u8, len int) {
	id := unsafe { data.vstring_with_len(len) }
	if id == 'back' {
		mut a := app()
		go_back(mut a)
		volt_refresh()
		return
	}
	on_event(id)
}

fn android_text(id string) string {
	mut len := 0
	data := C.volt_ui_text(id.str, &len)
	if data == unsafe { nil } {
		return ''
	}
	value := unsafe { data.vstring_with_len(len).clone() }
	C.volt_android_free_buffer(data)
	return value
}

fn android_after(seconds f64, callback ui.TimerFn) ui.TimerId {
	android_timer_id++
	android_timers[android_timer_id] = callback
	C.volt_ui_timer(android_timer_id, i64(math.max(0, seconds) * 1000))
	return ui.TimerId(android_timer_id)
}

fn delete_android_timer(id ui.TimerId) {
	callback := android_timers[u64(id)] or { return }
	android_timers.delete(u64(id))
	android_release_callback(voidptr(callback))
}

@[export: 'volt_ui_fire_timer']
fn android_fire_timer(id u64) {
	callback := android_timers[id] or { return }
	android_timers.delete(id)
	callback()
	android_release_callback(voidptr(callback))
	volt_refresh()
}

fn android_font_flags(style ui.TextStyle) int {
	return (if style.bold { 1 } else { 0 }) | (if style.italic { 2 } else { 0 }) |
		(if style.underline { 4 } else { 0 }) | (if style.strikethrough { 8 } else { 0 })
}

fn android_measure(text string, style ui.TextStyle) f64 {
	flags := android_font_flags(style)
	key := '${style.size}|${style.font_family}|${flags}|${text}'
	if width := android_widths[key] {
		return width
	}
	width := C.volt_ui_measure(text.str, style.size, style.font_family.str, flags)
	if android_widths.len >= 4096 {
		android_widths.clear()
	}
	android_widths[key] = width
	return width
}

fn android_wrap(text string, style ui.TextStyle, width f64) []string {
	if width <= 0 {
		return text.split('\n')
	}
	runes := text.runes()
	return composer_rows(runes, width, style).map(runes[it.start..it.end].string())
}
