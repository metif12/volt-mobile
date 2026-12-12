// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

struct ContactRename {
mut:
	open  bool
	busy  bool
	error string
}

fn open_contact_rename(mut a App) {
	if a.screen != .chat || a.chat.contact_user_id == 0 || a.rename_contact.busy {
		return
	}
	a.rename_contact = ContactRename{ open: true }
	volt_set_text('contact_nickname', a.chat.contact_nickname)
	volt_focus('contact_nickname')
}

fn close_contact_rename(mut a App) {
	if a.rename_contact.open {
		a.rename_contact.open = false
		volt_dismiss_keyboard()
	}
}

fn save_contact_nickname(mut a App) {
	if a.rename_contact.busy {
		return
	}
	nickname := volt_text('contact_nickname').trim_space()
	if nickname.runes().len > 64 || nickname.bytes().any(it < 32 || it == 127) {
		a.rename_contact.error = 'Enter a single-line nickname of up to 64 characters.'
		return
	}
	a.rename_contact.busy = true
	a.rename_contact.error = ''
	volt_dismiss_keyboard()
	api := a.api
	gen := a.session_gen
	user_id := a.chat.contact_user_id
	spawn fn [api, gen, user_id, nickname] () {
		saved := api.rename_contact(user_id, nickname) or {
			post(gen, fn (mut a App) {
				a.rename_contact.busy = false
				a.rename_contact.error = 'Could not save the nickname. Try again.'
			})
			return
		}
		post(gen, fn [saved, user_id] (mut a App) {
			a.rename_contact.busy = false
			close_contact_rename(mut a)
			for mut chat in a.dms {
				if chat.contact_user_id == user_id {
					chat.contact_nickname = saved
				}
			}
			if a.chat.contact_user_id == user_id {
				a.chat.contact_nickname = saved
				a.transcript_layout.invalidate_from(0)
			}
		})
	}()
}
