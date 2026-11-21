module main

import ui2

// Volt for Android and iOS: one ui2 code base. ui2 draws it with its own gg
// renderer on Android and with native UIKit controls on iOS; on the desktop it
// runs in a phone-sized window for development.

const app_version = '0.3.0'

fn main() {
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
	if input := platform_frame(mut a) {
		if apply_android_input(a.keyboard_field, input) {
			submit_field(mut a, a.keyboard_field)
		}
		if input.back {
			go_back(mut a)
		}
	}
	platform_set_back_enabled(mut a, a.screen in [.chat, .settings, .unlock]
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
	children := match a.screen {
		.login { login_screen(a, b, top) }
		.unlock { unlock_screen(a, b, top) }
		.home { home_screen(a, b, top) }
		.chat { chat_screen(mut a, b, top) }
		.settings { settings_screen(a, b, top) }
	}
	return ui2.screen(c_bg, children)
}

// submit_field handles Return in a text field.
fn submit_field(mut a App, field string) {
	match field {
		'login_user' { ui2.focus('login_pass') }
		'login_pass' { do_login(mut a) }
		'unlock_key' { do_unlock(mut a) }
		'composer' { send_current(mut a) }
		else {}
	}
}

fn go_back(mut a App) {
	match a.screen {
		.chat, .settings {
			ui2.dismiss_keyboard()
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

fn on_event(id string) {
	mut a := app()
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
			send_current(mut a)
		}
		'older' {
			load_older(mut a)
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
