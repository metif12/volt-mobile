module main

import ui2

// Native Android views and ui2's other backends share the same screens.
fn volt_text(id string) string {
	$if android {
		return android_text(id)
	} $else {
		return ui2.text(id)
	}
}

fn volt_set_text(id string, text string) {
	$if android {
		C.volt_ui_set_text(id.str, text.str)
	} $else {
		ui2.set_text(id, text)
	}
}

fn volt_focus(id string) {
	$if android {
		C.volt_ui_focus(id.str)
	} $else {
		ui2.focus(id)
	}
}

fn volt_dismiss_keyboard() {
	$if android {
		C.volt_ui_focus(c'')
	} $else {
		ui2.dismiss_keyboard()
	}
}

fn volt_scroll_offset(id string) f64 {
	$if android {
		return C.volt_ui_scroll_offset(id.str)
	} $else {
		return ui2.scroll_offset(id)
	}
}

fn volt_scroll_to_offset(id string, offset f64) {
	$if android {
		C.volt_ui_scroll_to(id.str, offset)
	} $else {
		ui2.scroll_to_offset(id, offset)
	}
}

fn volt_bounds() ui2.Rect {
	$if android {
		return android_bounds
	} $else {
		return ui2.bounds()
	}
}

fn volt_refresh() {
	$if android {
		C.volt_wake()
	} $else {
		ui2.refresh()
	}
}

fn volt_request_refresh() {
	$if android {
		C.volt_wake()
	} $else {
		ui2.request_refresh()
	}
}

fn volt_after(seconds f64, callback ui2.TimerFn) ui2.TimerId {
	$if android {
		return android_after(seconds, callback)
	} $else {
		return ui2.after(seconds, callback)
	}
}

fn volt_cancel_timer(id ui2.TimerId) {
	$if android {
		delete_android_timer(id)
	} $else {
		ui2.cancel_timer(id)
	}
}

fn volt_measure_text_width(text string, style ui2.TextStyle) f64 {
	$if android {
		return android_measure(text, style)
	} $else {
		return ui2.measure_text_width(text, style)
	}
}

fn volt_wrap_text_to_width(text string, style ui2.TextStyle, width f64) []string {
	$if android {
		return android_wrap(text, style, width)
	} $else {
		return ui2.wrap_text_to_width(text, style, width)
	}
}

fn volt_text_measurement_exact() bool {
	$if android {
		return true
	} $else {
		return ui2.text_measurement_exact()
	}
}
