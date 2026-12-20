// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os
import ui

// Platform services shared by the screens and the Android connection process.
$if android {
	#include "@DIR/platform_android.h"
}

$if ios {
	#include "@DIR/platform_ios.h"
}

fn C.volt_android_set_back_enabled(enabled int)
fn C.volt_ios_record_events(cb fn (int))
fn C.volt_ios_observe_keyboard(cb fn ())
fn C.volt_ios_keyboard_height() f64
fn C.volt_ios_safe_bottom() f64
fn C.volt_android_clipboard_has_image() int
fn C.volt_android_save_clipboard_image(path &char) int
fn C.volt_android_pick_photo(png_limit int, shared_uri &char, video bool, circle bool) int
fn C.volt_android_pick_file() int
fn C.volt_ios_pick_file(cb fn ()) int
fn C.volt_android_start_camera(video bool) int
fn C.volt_ios_start_camera(video bool, translate fn (&char) &char, cb fn ()) int
fn C.volt_android_play_video(path &char)
fn C.volt_ios_play_video(path &char)
fn C.volt_android_save_to_gallery(path &char, video int) int
fn C.volt_android_take_gallery_result() int
fn C.volt_ios_save_to_gallery(path &char, video int, done fn (int)) int
fn C.volt_android_take_photo(result &C.VoltPhotoResult) int
fn C.volt_android_free_buffer(data voidptr)
fn C.volt_ios_pick_photo(png_limit int, translate fn (&char) &char, cb fn ()) int
fn C.volt_ios_take_photo(result &C.VoltPhotoResult) int
fn C.volt_ios_clipboard_has_image() int
fn C.volt_ios_save_clipboard_image(path &char) int
fn C.volt_ios_install_paste_command(cb fn ()) int
fn C.volt_ios_take_paste() int
fn C.volt_android_cancel_chat_notification(chat_id int)
fn C.volt_android_cancel_all_notifications()
fn C.volt_android_toggle_nice_emoji()
fn C.volt_android_nice_emoji_state() int
fn C.volt_android_set_connection_service(run int, session int)
fn C.volt_android_open_notification_settings()
fn C.volt_android_open_battery_settings()
fn C.volt_android_is_foreground() int
fn C.volt_android_take_open_chat(server_id &int) int
fn C.volt_android_set_viewing(viewing int)
fn C.volt_android_set_call_ring(id &char, ringing int)
fn C.volt_android_open_browser(url &char, workspace bool) int
fn C.volt_ios_open_browser(url &char, closed fn ()) int

fn platform_open_browser(url string, workspace bool) bool {
	$if android {
		return C.volt_android_open_browser(&char(url.str), workspace) != 0
	} $else $if ios {
		if workspace {
			return C.volt_ios_open_browser(&char(url.str), fn () {
				on_event('web_workspace_return')
			}) != 0
		}
		return C.volt_ios_open_browser(&char(url.str), unsafe { nil }) != 0
	} $else {
		os.open_uri(url) or { return false }
		return true
	}
}

fn platform_app_version() string {
	$if android {
		return android_version
	} $else {
		return app_version
	}
}

fn platform_data_dir() string {
	$if android {
		return android_files_dir
	} $else $if ios {
		return os.join_path(os.home_dir(), 'Library', 'Application Support', 'Volt')
	} $else {
		return os.join_path(os.config_dir() or { os.home_dir() }, 'volt-mobile')
	}
}

fn platform_init() {
	$if ios {
		C.volt_ios_record_events(fn (phase int) {
			on_event(match phase {
				0 { 'record_hold' }
				1 { 'record_release' }
				else { 'record_cancel' }
			})
		})
		C.volt_ios_observe_keyboard(fn () {
			volt_refresh()
		})
	}
}

// UIKit reports the area covered by the keyboard or home indicator.
fn bottom_inset() f64 {
	$if ios {
		kb := C.volt_ios_keyboard_height()
		if kb > 0 {
			return kb
		}
		return C.volt_ios_safe_bottom()
	} $else {
		return 0
	}
}

fn top_inset() f64 {
	$if android {
		return 0
	} $else {
		return ui.safe_area_top()
	}
}

fn platform_take_paste() bool {
	$if ios {
		// UIKit creates the scene’s view controller after launch.
		C.volt_ios_install_paste_command(fn () {
			volt_refresh()
		})
		return C.volt_ios_take_paste() != 0
	} $else {
		return false
	}
}

fn platform_set_back_enabled(mut app App, enabled bool) {
	if enabled == app.back_enabled {
		return
	}
	app.back_enabled = enabled
	$if android {
		C.volt_android_set_back_enabled(if enabled { 1 } else { 0 })
	}
}

// platform_clipboard_has_image reports whether the clipboard holds an image.
// ui reads it on macOS; phones need their own clipboard calls.
fn platform_clipboard_has_image() bool {
	$if ios {
		return C.volt_ios_clipboard_has_image() != 0
	} $else $if android {
		return C.volt_android_clipboard_has_image() != 0
	} $else {
		return ui.clipboard_has_image()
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
		return ui.save_clipboard_image_png(path)
	}
}

struct C.VoltPhotoResult {
	request     int
	status      int
	width       int
	height      int
	duration_ms int
	len         int
	data        &u8
	name        &char
}

struct PhotoResult {
	request     int
	name        string
	problem     string
	width       int
	height      int
	duration_ms int
	bytes       []u8
}

fn platform_has_photo_picker() bool {
	$if android || ios {
		return true
	} $else {
		return false
	}
}

// video_translate localizes the video editor's status text for the native side.
fn video_translate(key &char) &char {
	text := tr(unsafe { tos2(&u8(key)) })
	return &char(text.str)
}

fn platform_pick_photo(png_limit int) int {
	$if android {
		return C.volt_android_pick_photo(png_limit, unsafe { nil }, false, false)
	} $else $if ios {
		return C.volt_ios_pick_photo(png_limit, video_translate, fn () {
			volt_refresh()
		})
	} $else {
		return 0
	}
}

// platform_start_camera opens the device camera for a photo or a video.
fn platform_start_camera(video bool) int {
	$if android {
		return C.volt_android_start_camera(video)
	} $else $if ios {
		return C.volt_ios_start_camera(video, video_translate, fn () {
			volt_refresh()
		})
	} $else {
		return 0
	}
}

// platform_pick_file opens the system document picker. Its result arrives
// through platform_take_photo with a name.
fn platform_pick_file() int {
	$if android {
		return C.volt_android_pick_file()
	} $else $if ios {
		return C.volt_ios_pick_file(fn () {
			volt_refresh()
		})
	} $else {
		return 0
	}
}

fn platform_prepare_shared_media(uri string, video bool) int {
	$if android {
		return C.volt_android_pick_photo(0, &char(uri.str), video, false)
	} $else {
		return 0
	}
}

fn platform_take_photo() ?PhotoResult {
	$if android || ios {
		mut result := C.VoltPhotoResult{}
		available := $if android {
			C.volt_android_take_photo(&result)
		} $else {
			C.volt_ios_take_photo(&result)
		}
		if available == 0 {
			return none
		}
		defer {
			$if android {
				C.volt_android_free_buffer(voidptr(result.data))
				C.volt_android_free_buffer(voidptr(result.name))
			} $else {
				C.free(voidptr(result.data))
				C.free(voidptr(result.name))
			}
		}
		name := if result.name != nil {
			unsafe { cstring_to_vstring(result.name) }
		} else {
			''
		}
		problem := match result.status {
			0 { '' } // selected or cancelled
			1 { 'Could not open the media picker' }
			3 { 'Choose a video up to 128 MiB.' }
			4 { 'Choose a video up to 2 minutes long.' }
			5 { 'Could not compress the video.' }
			6 {
				$if android {
					'The compressed video exceeds 20 MiB.'
				} $else {
					'The compressed video exceeds 4 MiB.'
				}
			}
			7 { 'Could not open the camera' }
			8 { 'The file is too large (the limit is 32 MB)' }
			else { 'Could not read the selected photo' }
		}
		return PhotoResult{
			request:     result.request
			name:        name
			problem:     problem
			width:       result.width
			height:      result.height
			duration_ms: result.duration_ms
			bytes:       if result.len > 0 {
				unsafe { result.data.vbytes(result.len).clone() }
			} else {
				[]u8{}
			}
		}
	} $else {
		return none
	}
}

fn platform_play_video(path string) {
	$if android {
		C.volt_android_play_video(&char(path.str))
	} $else $if ios {
		C.volt_ios_play_video(&char(path.str))
	} $else {
		os.open_uri(path) or {}
	}
}

// platform_can_save_to_gallery reports whether the platform has a photo
// gallery to save attachments to.
fn platform_can_save_to_gallery() bool {
	$if android || ios {
		return true
	} $else {
		return false
	}
}

// platform_save_to_gallery copies a downloaded image or video into the
// device's photo gallery. Returns 0 saved, 1 permission missing, 2 failed or
// 3 pending (iOS reports the outcome through gallery_saved, Android through
// platform_take_gallery_result).
fn platform_save_to_gallery(path string, video bool) int {
	$if android {
		return C.volt_android_save_to_gallery(&char(path.str), if video { 1 } else { 0 })
	} $else $if ios {
		return C.volt_ios_save_to_gallery(&char(path.str), if video { 1 } else { 0 },
			gallery_saved)
	} $else {
		return 2
	}
}

// platform_take_gallery_result returns the outcome of a finished Android
// gallery save, once.
fn platform_take_gallery_result() ?int {
	$if android {
		result := C.volt_android_take_gallery_result()
		if result >= 0 {
			return result
		}
	}
	return none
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

// platform_seen_chat removes a chat's notification once it is opened.
fn platform_seen_chat(chat_id int) {
	$if android {
		C.volt_android_cancel_chat_notification(chat_id)
	}
}

// Android draws emoji from the downloaded nice emoji pack while this is on.
const nice_emoji_off = -1
const nice_emoji_failed = -2
const nice_emoji_ready = 100

fn platform_toggle_nice_emoji() {
	$if android {
		C.volt_android_toggle_nice_emoji()
	}
}

// platform_nice_emoji_state is nice_emoji_off, nice_emoji_failed, the percent
// of the pack prepared, or nice_emoji_ready.
fn platform_nice_emoji_state() int {
	$if android {
		return C.volt_android_nice_emoji_state()
	} $else {
		return nice_emoji_off
	}
}

fn platform_clear_notifications() {
	$if android {
		C.volt_android_cancel_all_notifications()
	}
}

// The Android service owns the signed-in socket independently of the window.
fn platform_stay_connected(run bool, session int) {
	$if android {
		C.volt_android_set_connection_service(if run { 1 } else { 0 }, session)
	}
}

fn platform_set_viewing(viewing int) {
	$if android {
		C.volt_android_set_viewing(viewing)
	}
}

fn platform_set_call_ring(id string, ringing bool) {
	$if android {
		C.volt_android_set_call_ring(&char(id.str), if ringing { 1 } else { 0 })
	}
}

fn platform_open_notification_settings() {
	$if android {
		C.volt_android_open_notification_settings()
	}
}

fn platform_open_battery_settings() {
	$if android {
		C.volt_android_open_battery_settings()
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
