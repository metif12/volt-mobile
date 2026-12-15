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
