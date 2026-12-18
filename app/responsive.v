// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math

// Wide windows (tablets, iPad, desktop) show the chat list beside the
// conversation instead of replacing it.
const wide_breakpoint = 700.0
const chat_list_max_w = 360.0
const settings_max_w = 560.0

fn two_pane(width f64) bool {
	return width >= wide_breakpoint
}

// two_pane_widths splits the window into the chat list and the content pane.
fn two_pane_widths(width f64) (f64, f64) {
	if !two_pane(width) {
		return width, 0
	}
	list := math.min(chat_list_max_w, width * 0.4)
	return list, width - list
}

// chat_viewport_width is the width the open conversation is laid out at:
// the conversation pane in the two-pane layout, the whole window otherwise.
fn chat_viewport_width() f64 {
	width := volt_bounds().width
	if two_pane(width) {
		_, content := two_pane_widths(width)
		return content
	}
	return width
}

// chat_list_visible reports whether the chat list is on screen, either on
// its own or beside an open conversation.
fn chat_list_visible(a &App) bool {
	return a.screen == .home || (a.screen == .chat && two_pane(volt_bounds().width))
}

// is_open_chat reports whether chat_id is the conversation already open, so
// tapping its row in the two-pane chat list keeps the transcript and draft.
fn is_open_chat(a &App, chat_id int) bool {
	return a.screen == .chat && a.chat.id == chat_id && a.chat.thread_id == 0
		&& !a.thread_browser.open && a.incoming_share.payload == ''
}
