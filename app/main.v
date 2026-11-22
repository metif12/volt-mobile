module main

import ui2

// Volt for Android and iOS: one ui2 code base. ui2 draws it with its own gg
// renderer on Android and with native UIKit controls on iOS; on the desktop it
// runs in a phone-sized window for development.

const app_version = '0.3.0'

fn main() {
	$if android || (macos && ui2_custom_rendering ?) {
		// ui2 rebuilds on scroll when a handler is registered. The lists
		// need that rebuild to mount rows entering the viewport.
		ui2.on_scroll(fn (_ string) {})
	}
	$if !ios {
		ui2.on_key_event(on_key_event)
	}
	$if ios {
		ui2.run(build, on_event)
	} $else {
		ui2.run_window('Volt', 400, 820, build, on_event)
	}
}

fn build() ui2.Element {
	mut a := app()
	if !a.started {
		start(mut a)
	}
	drain_inbox(mut a)
	voice_media_events(mut a)
	if input := platform_frame(mut a) {
		if a.call.phase == .idle && a.call_notice == '' && a.image_viewer.path == '' && a.reaction_target == 0 && a.pending_image.bytes.len == 0
			&& apply_android_input(a.keyboard_field, input) {
			submit_field(mut a, a.keyboard_field)
		}
		if input.back {
			go_back(mut a)
		}
		if input.paste && a.screen == .chat && a.image_viewer.path == '' && a.reaction_target == 0 && a.call.phase == .idle
			&& a.call_notice == '' {
			paste_image(mut a)
		}
	}
	if a.send_pressed {
		a.send_pressed = false
		if a.screen == .chat && a.pending_image.bytes.len == 0 {
			send_current(mut a)
		}
	}
	if req := platform_take_open_chat() {
		a.image_viewer = ImageViewer{}
		open_chat_request(mut a, req)
	}
	if photo := platform_take_photo() {
		finish_photo_pick(mut a, photo)
	}
	viewing := viewing_for(a)
	if viewing != a.viewing {
		a.viewing = viewing
		platform_set_viewing(viewing)
	}
	send_read_receipt(mut a)
	platform_set_back_enabled(mut a, a.call.phase != .idle || a.call_notice != ''
		|| a.screen in [.chat, .settings, .unlock]
		|| (a.screen == .home && a.server.id > 0))
	// The keyboard coming up shrinks the transcript from below; keep the
	// newest messages in view.
	inset := bottom_inset()
	if inset > a.bottom_inset && a.screen == .chat {
		a.scroll_bottom = 2
	}
	a.bottom_inset = inset
	b := ui2.bounds()
	top := top_inset()
	mut children := match a.screen {
		.login { login_screen(a, b, top) }
		.unlock { unlock_screen(a, b, top) }
		.home { home_screen(a, b, top) }
		.chat { chat_screen(mut a, b, top) }
		.settings { settings_screen(a, b, top) }
	}
	if a.image_viewer.path != '' {
		children << image_viewer(a.image_viewer, b, top)
	}
	if a.reaction_target > 0 {
		children << reaction_picker(b, a.bottom_inset)
	}
	if a.pending_image.bytes.len > 0 {
		children << send_image_dialog(b, a.bottom_inset)
	}
	if a.call.phase != .idle || a.call_notice != '' {
		children << voice_call_view(a.call, a.call_notice, b)
	}
	return ui2.screen(c_bg, children)
}

// submit_field handles Return in a text field.
fn submit_field(mut a App, field string) {
	match field {
		'login_user' { ui2.focus('login_pass') }
		'login_pass' { do_login(mut a) }
		'unlock_key' { do_unlock(mut a) }
		else {}
	}
}

fn go_back(mut a App) {
	if a.call.phase != .idle {
		return
	}
	if a.call_notice != '' {
		a.call_notice = ''
		return
	}
	if a.image_viewer.path != '' {
		a.image_viewer = ImageViewer{}
		return
	}
	if a.pending_image.bytes.len > 0 {
		discard_pending_image(mut a)
		return
	}
	if a.reaction_target > 0 {
		a.reaction_target = 0
		return
	}
	match a.screen {
		.chat, .settings {
			ui2.dismiss_keyboard()
			a.reply_to_id = 0
			a.status = ''
			a.screen = .home
		}
		.home {
			if a.server.id > 0 {
				a.server = ServerItem{}
				a.channels = []
			}
		}
		.unlock {
			logout(mut a, '')
		}
		.login {}
	}
}

// on_key_event catches Cmd+V (Ctrl+V) with an image on the clipboard before
// the composer pastes it as nothing. iOS has its own key command
// (platform_ios.h), and Android's keyboard goes through VActivity.
fn on_key_event(event ui2.KeyEvent) {
	$if !ios {
		mut a := app()
		if a.reaction_target > 0 || a.pending_image.bytes.len > 0 {
			if event.code == .escape {
				go_back(mut a)
				ui2.consume_key()
				ui2.refresh()
			}
			return
		}
		if event.code != .v || !(event.cmd || event.ctrl) || event.shift || event.alt {
			return
		}
		if a.screen != .chat || a.image_viewer.path != '' || !platform_clipboard_has_image() {
			return
		}
		ui2.consume_key()
		paste_image(mut a)
		ui2.refresh()
	}
}

fn on_event(id string) {
	mut a := app()
	if a.call.phase != .idle || a.call_notice != '' {
		voice_action(mut a, id)
		ui2.refresh()
		return
	}
	if a.image_viewer.path != '' {
		if id == 'close_image' {
			go_back(mut a)
			ui2.refresh()
		}
		return
	}
	if a.pending_image.bytes.len > 0 {
		match id {
			'send_normal_image', 'send_blurred_image' {
				send_image(mut a, id == 'send_blurred_image')
			}
			'cancel_image', 'cancel_image_backdrop', 'back' { discard_pending_image(mut a) }
			else {}
		}
		ui2.refresh()
		return
	}
	if a.reaction_target > 0 {
		if id.starts_with('reaction_choice:') {
			toggle_reaction(mut a, a.reaction_target, id.all_after(':'))
			a.reaction_target = 0
		} else if id == 'close_reaction_picker' || id == 'back' {
			a.reaction_target = 0
		}
		ui2.refresh()
		return
	}
	match id {
		'login_next' {
			ui2.focus('login_pass')
		}
		'login' {
			do_login(mut a)
		}
		'unlock' {
			do_unlock(mut a)
		}
		'logout' {
			logout(mut a, '')
		}
		'settings' {
			a.status = ''
			a.screen = .settings
			update_message_alignment(mut a, none)
		}
		'mobile_messages_left' {
			update_message_alignment(mut a, !a.mobile_messages_left)
		}
		'back', 'servers_back' {
			go_back(mut a)
		}
		'tab:direct' {
			a.tab = .direct
		}
		'tab:servers' {
			a.tab = .servers
		}
		'retry' {
			a.status = ''
			if a.private_key.is_valid() {
				load_home(mut a)
			} else {
				resume_session(mut a)
			}
		}
		'send' {
			$if android {
				// The IME can have text queued when the user taps Send.
				a.send_pressed = true
			} $else {
				send_current(mut a)
			}
		}
		'cancel_reply' {
			a.reply_to_id = 0
		}
		'older' {
			load_older(mut a)
		}
		'paste_image' {
			paste_image(mut a)
		}
		'pick_photo' {
			pick_photo(mut a)
		}
		'call_start' {
			$if android {
				start_voice_call(mut a)
			}
		}
		'notification_settings' {
			platform_open_notification_settings()
		}
		'battery_settings' {
			platform_open_battery_settings()
		}
		else {
			if id.starts_with('chat:') {
				chat_id := id.all_after(':').int()
				for chat in a.dms {
					if chat.id == chat_id {
						open_chat(mut a, chat)
						break
					}
				}
			} else if id.starts_with('channel:') {
				chat_id := id.all_after(':').int()
				for chat in a.channels {
					if chat.id == chat_id {
						open_chat(mut a, chat)
						break
					}
				}
			} else if id.starts_with('resend:') {
				resend(mut a, id.all_after(':'))
			} else if id.starts_with('reply:') {
				begin_reply(mut a, id.all_after(':').int())
			} else if id.starts_with('reaction_picker:') {
				begin_reaction(mut a, id.all_after(':').int())
			} else if id.starts_with('reaction:') {
				target := id.all_after(':')
				toggle_reaction(mut a, target.all_before(':').int(), target.all_after(':'))
			} else if id.starts_with('image_open:') {
				open_image(mut a, id.all_after(':'))
			} else if id.starts_with('image_reveal:') {
				a.revealed_images[id.all_after(':').int()] = true
			} else if id.starts_with('image_retry:') {
				parts := id.split(':')
				if parts.len == 3 {
					retry_image(mut a, parts[1].int(), parts[2].int())
				}
			} else if id.starts_with('server:') {
				server_id := id.all_after(':').int()
				for server in a.servers {
					if server.id == server_id {
						open_server(mut a, server)
						break
					}
				}
			}
		}
	}
	ui2.refresh()
}
