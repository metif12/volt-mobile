module main

import os
import ui2

// Platform glue the shared screens need: where to keep the session, how much
// of the bottom edge the keyboard or home indicator covers, Android's soft
// keyboard, which a NativeActivity does not get on its own, and Android's
// notifications.

$if android {
	import sokol.sapp

	#include "@DIR/platform_android.h"
}

$if ios {
	#include "@DIR/platform_ios.h"
}

fn C.volt_android_show_keyboard(show int, multiline int)
fn C.volt_android_reset_composer_input()
fn C.volt_android_set_back_enabled(enabled int)
fn C.volt_android_take_input(buf &u8, cap int) int
fn C.volt_android_install_wake(cb fn ())
fn C.volt_android_keyboard_px() int
fn C.volt_android_status_bar_px() int
fn C.volt_ios_observe_keyboard(cb fn ())
fn C.volt_ios_keyboard_height() f64
fn C.volt_ios_safe_bottom() f64
fn C.volt_android_clipboard_has_image() int
fn C.volt_android_save_clipboard_image(path &char) int
fn C.volt_android_pick_photo() int
fn C.volt_android_take_photo(result &C.VoltPhotoResult) int
fn C.volt_android_free_photo(data &u8)
fn C.volt_ios_clipboard_has_image() int
fn C.volt_ios_save_clipboard_image(path &char) int
fn C.volt_ios_install_paste_command(cb fn ()) int
fn C.volt_ios_take_paste() int
fn C.volt_android_notify(chat_id int, server_id int, msg_id int, sender &char, conversation &char, text &char, time_ms i64)
fn C.volt_android_cancel_chat_notification(chat_id int)
fn C.volt_android_cancel_all_notifications()
fn C.volt_android_set_connection_service(run int)
fn C.volt_android_open_notification_settings()
fn C.volt_android_is_foreground() int
fn C.volt_android_take_open_chat(server_id &int) int
fn C.volt_android_claim_socket() int
fn C.volt_android_socket_owner() int

// Codes VActivity.java queues for keys that are not text.
const android_key_backspace = 1
const android_key_enter = 2
const android_key_back = 3
const android_key_paste_image = 4

fn platform_data_dir() string {
	$if android {
		activity := unsafe { &os.NativeActivity(sapp.android_get_native_activity()) }
		if activity != unsafe { nil } && activity.internalDataPath != unsafe { nil } {
			return unsafe { cstring_to_vstring(activity.internalDataPath) }
		}
		return '/data/local/tmp/volt'
	} $else $if ios {
		return os.join_path(os.home_dir(), 'Library', 'Application Support', 'Volt')
	} $else {
		return os.join_path(os.config_dir() or { os.home_dir() }, 'volt-mobile')
	}
}

fn platform_init() {
	$if ios {
		C.volt_ios_observe_keyboard(fn () {
			ui2.refresh()
		})
	}
}

// bottom_inset is the height covered at the bottom: the keyboard while it is
// up, otherwise the home indicator. Android's surface keeps its full height
// under the keyboard, so VActivity reports the covered pixels.
fn bottom_inset() f64 {
	$if ios {
		kb := C.volt_ios_keyboard_height()
		if kb > 0 {
			return kb
		}
		return C.volt_ios_safe_bottom()
	} $else $if android {
		scale := ui2.scale()
		return if scale > 0 { f64(C.volt_android_keyboard_px()) / scale } else { 0 }
	} $else {
		return 0
	}
}

fn top_inset() f64 {
	$if android {
		scale := ui2.scale()
		return if scale > 0 { f64(C.volt_android_status_bar_px()) / scale } else { 0 }
	}
	return ui2.safe_area_top()
}

// PlatformInput is what arrived since the last frame outside ui2: Android's
// soft keyboard and Back, and a hardware Cmd+V (Ctrl+V) with an image on the
// clipboard on Android and iOS.
struct PlatformInput {
	text      string
	backspace int
	enter     bool
	back      bool
	paste     bool
}

// platform_frame runs at the start of every build. On Android it shows or
// hides the keyboard as text fields gain and lose focus and returns the typing
// and Back presses that arrived from VActivity since the last build. On iOS
// it reports Cmd+V with an image, caught by a key command.
fn platform_frame(mut app App) ?PlatformInput {
	$if ios {
		// The window's view controller exists only once UIKit set up the
		// scene, so this keeps trying until it does.
		C.volt_ios_install_paste_command(fn () {
			ui2.refresh()
		})
		if C.volt_ios_take_paste() != 0 {
			return PlatformInput{
				paste: true
			}
		}
		return none
	} $else $if android {
		focused := ui2.focused_id()
		if focused != app.keyboard_field {
			app.keyboard_field = focused
			C.volt_android_show_keyboard(if focused != '' { 1 } else { 0 }, if focused == 'composer' {
				1
			} else {
				0
			})
		}
		C.volt_android_install_wake(fn () {
			ui2.request_refresh()
		})
		mut buf := [16384]u8{}
		n := C.volt_android_take_input(&buf[0], buf.len)
		if n <= 0 {
			return none
		}
		return decode_android_input(buf[..n], focused == 'composer')
	} $else {
		return none
	}
}

fn decode_android_input(bytes []u8, multiline bool) PlatformInput {
	mut text := []u8{cap: bytes.len}
	mut backspace := 0
	mut enter := false
	mut back := false
	mut paste := false
	for c in bytes {
		match c {
			android_key_back { back = true }
			android_key_paste_image { paste = true }
			android_key_backspace {
				if text.len > 0 {
					// Drop a whole UTF-8 sequence.
					for text.len > 0 {
						if text.pop() & 0xc0 != 0x80 {
							break
						}
					}
				} else {
					backspace++
				}
			}
			android_key_enter {
				if multiline {
					text << `\n`
				} else {
					enter = true
				}
			}
			else { text << c }
		}
	}
	return PlatformInput{
		text:      text.bytestr()
		backspace: backspace
		enter:     enter
		back:      back
		paste:     paste
	}
}

fn platform_reset_composer_input() {
	$if android {
		C.volt_android_reset_composer_input()
	}
}

// platform_set_back_enabled tells Android whether the app handles Back.
// While it does, Back goes to the queue as android_key_back; at the root,
// the system closes the app as usual.
fn platform_set_back_enabled(mut app App, enabled bool) {
	if enabled == app.back_enabled {
		return
	}
	app.back_enabled = enabled
	$if android {
		C.volt_android_set_back_enabled(if enabled { 1 } else { 0 })
	}
}

// apply_android_input edits the focused field and reports whether Enter was
// pressed in it.
fn apply_android_input(field string, input PlatformInput) bool {
	if field == '' {
		return false
	}
	$if android {
		if field == 'composer' {
			apply_android_composer_input(field, input)
			return false
		}
	}
	mut value := ui2.text(field).runes()
	for _ in 0 .. input.backspace {
		if value.len > 0 {
			value.delete_last()
		}
	}
	updated := value.string() + input.text
	if updated != ui2.text(field) {
		ui2.set_text(field, updated)
	}
	return input.enter
}

$if android {
	fn apply_android_composer_input(field string, input PlatformInput) {
		mut backspaces := input.backspace
		if backspaces > 0 && ui2.text_area_selection_length(field) > 0 {
			ui2.insert_text_area_text(field, '')
			backspaces--
		}
		if backspaces > 0 {
			value := ui2.text(field)
			caret := ui2.code_editor_selection_from_native(value, ui2.text_area_caret(field), 0).caret
			anchor := if caret > backspaces { caret - backspaces } else { 0 }
			location, length := ui2.code_editor_selection_to_native(value, ui2.TextSelection{anchor, caret})
			ui2.text_area_set_selection(field, location, length)
		}
		if backspaces > 0 || input.text != '' {
			ui2.insert_text_area_text(field, input.text)
		}
	}
}

// platform_clipboard_has_image reports whether the clipboard holds an image.
// ui2 reads it on macOS; phones need their own clipboard calls.
fn platform_clipboard_has_image() bool {
	$if ios {
		return C.volt_ios_clipboard_has_image() != 0
	} $else $if android {
		return C.volt_android_clipboard_has_image() != 0
	} $else {
		return ui2.clipboard_has_image()
	}
}

// platform_save_clipboard_image writes the clipboard's image to path: PNG on
// macOS, the original encoding where the platform keeps one.
fn platform_save_clipboard_image(path string) bool {
	$if ios {
		return C.volt_ios_save_clipboard_image(&char(path.str)) != 0
	} $else $if android {
		return C.volt_android_save_clipboard_image(&char(path.str)) != 0
	} $else {
		return ui2.save_clipboard_image_png(path)
	}
}

struct C.VoltPhotoResult {
	request int
	status  int
	width   int
	height  int
	len     int
	data    &u8
}

struct PhotoResult {
	request int
	problem string
	width   int
	height  int
	bytes   []u8
}

fn platform_has_photo_picker() bool {
	$if android {
		return true
	} $else {
		return false
	}
}

fn platform_pick_photo() int {
	$if android {
		return C.volt_android_pick_photo()
	} $else {
		return 0
	}
}

fn platform_take_photo() ?PhotoResult {
	$if android {
		mut result := C.VoltPhotoResult{}
		if C.volt_android_take_photo(&result) == 0 {
			return none
		}
		defer {
			C.volt_android_free_photo(result.data)
		}
		problem := match result.status {
			0 { '' } // selected or cancelled
			1 { 'Could not open the photo picker' }
			else { 'Could not read the selected photo' }
		}
		return PhotoResult{
			request: result.request
			problem: problem
			width:   result.width
			height:  result.height
			bytes:   if result.len > 0 {
				unsafe { result.data.vbytes(result.len).clone() }
			} else {
				[]u8{}
			}
		}
	} $else {
		return none
	}
}

// platform_has_notifications reports whether the platform posts message
// notifications.
fn platform_has_notifications() bool {
	$if android {
		return true
	} $else {
		return false
	}
}

fn platform_notify(n MessageNotification) {
	$if android {
		C.volt_android_notify(n.chat_id, n.server_id, n.msg_id, &char(n.sender.str),
			&char(n.conversation.str), &char(n.text.str), n.time_ms)
	}
}

// platform_seen_chat removes a chat's notification once it is opened.
fn platform_seen_chat(chat_id int) {
	$if android {
		C.volt_android_cancel_chat_notification(chat_id)
	}
}

fn platform_clear_notifications() {
	$if android {
		C.volt_android_cancel_all_notifications()
	}
}

// platform_stay_connected keeps the process, and so the socket, alive in the
// background while signed in: Android's ConnectionService.
fn platform_stay_connected(run bool) {
	$if android {
		C.volt_android_set_connection_service(if run { 1 } else { 0 })
	}
}

fn platform_open_notification_settings() {
	$if android {
		C.volt_android_open_notification_settings()
	}
}

// platform_foreground reports whether the app is on screen. Only Android
// tells; elsewhere it counts as always on screen.
fn platform_foreground() bool {
	$if android {
		return C.volt_android_is_foreground() != 0
	} $else {
		return true
	}
}

struct OpenChatRequest {
	chat_id   int
	server_id int
}

// platform_take_open_chat returns the chat of a tapped notification, once.
fn platform_take_open_chat() ?OpenChatRequest {
	$if android {
		mut server_id := 0
		chat_id := C.volt_android_take_open_chat(&server_id)
		if chat_id > 0 {
			return OpenChatRequest{
				chat_id:   chat_id
				server_id: server_id
			}
		}
	}
	return none
}

// platform_claim_socket makes a new socket the process's only one. Android
// can run main() again in a process that still has the previous program's
// socket thread; it closes once another claims the connection.
fn platform_claim_socket() int {
	$if android {
		return C.volt_android_claim_socket()
	} $else {
		return 0
	}
}

fn platform_socket_owner() int {
	$if android {
		return C.volt_android_socket_owner()
	} $else {
		return 0
	}
}
