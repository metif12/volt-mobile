// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import ui

// Native Android views and ui's other backends share the same screens.
fn volt_text(id string) string {
	$if android {
		return android_text(id)
	} $else {
		return ui.text(id)
	}
}

fn volt_set_text(id string, text string) {
	$if android {
		C.volt_ui_set_text(id.str, text.str)
	} $else {
		ui.set_text(id, text)
	}
}

fn volt_focus(id string) {
	$if android {
		C.volt_ui_focus(id.str)
	} $else {
		ui.focus(id)
	}
}

fn volt_dismiss_keyboard() {
	$if android {
		C.volt_ui_focus(c'')
	} $else {
		ui.dismiss_keyboard()
	}
}

fn volt_scroll_offset(id string) f64 {
	$if android {
		return C.volt_ui_scroll_offset(id.str)
	} $else {
		return ui.scroll_offset(id)
	}
}

fn volt_scroll_to_offset(id string, offset f64) {
	$if android {
		C.volt_ui_scroll_to(id.str, offset)
	} $else {
		ui.scroll_to_offset(id, offset)
	}
}

fn volt_bounds() ui.Rect {
	$if android {
		return android_bounds
	} $else {
		return ui.bounds()
	}
}

fn volt_refresh() {
	$if android {
		C.volt_wake()
	} $else {
		ui.refresh()
	}
}

fn volt_request_refresh() {
	$if android {
		C.volt_wake()
	} $else {
		ui.request_refresh()
	}
}

fn volt_after(seconds f64, callback ui.TimerFn) ui.TimerId {
	$if android {
		return android_after(seconds, callback)
	} $else {
		return ui.after(seconds, callback)
	}
}

// volt_pull_refresh lets the user reload the scroll with this id by pulling
// it down: the pull sends action to on_event. The native spinner runs while
// refreshing is true. Call it each time the scroll is built.
fn volt_pull_refresh(id string, action string, refreshing bool) {
	$if android {
		android_pull[id] = AndroidPullRefresh{
			action:     action
			refreshing: refreshing
		}
	} $else $if ios {
		ui.set_pull_refresh(id, action)
		if !refreshing {
			ui.end_pull_refresh(id)
		}
	}
}

// volt_end_pull_refresh stops the spinner of a pull the app ignored.
fn volt_end_pull_refresh(id string) {
	$if ios {
		ui.end_pull_refresh(id)
	}
}

fn volt_cancel_timer(id ui.TimerId) {
	$if android {
		delete_android_timer(id)
	} $else {
		ui.cancel_timer(id)
	}
}

fn volt_measure_text_width(text string, style ui.TextStyle) f64 {
	$if android {
		return android_measure(text, style)
	} $else {
		return ui.measure_text_width(text, style)
	}
}

fn volt_wrap_text_to_width(text string, style ui.TextStyle, width f64) []string {
	$if android {
		return android_wrap(text, style, width)
	} $else {
		return ui.wrap_text_to_width(text, style, width)
	}
}

fn volt_text_measurement_exact() bool {
	$if android {
		return true
	} $else {
		return ui.text_measurement_exact()
	}
}
