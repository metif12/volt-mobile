// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn test_two_pane_breakpoint() {
	assert !two_pane(wide_breakpoint - 1)
	assert two_pane(wide_breakpoint)
	assert two_pane(1920)
}

fn test_two_pane_widths() {
	list, content := two_pane_widths(1000)
	assert list == 360 && content == 640
	narrow_list, narrow_content := two_pane_widths(700)
	assert narrow_list == 280 && narrow_content == 420
	phone_w, empty_w := two_pane_widths(400)
	assert phone_w == 400 && empty_w == 0
}
