// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import time
import x.json2

const typing_refresh_ms = 3000
const typing_expiry_ms = 6000

struct TypingUpdate {
	chat_id   int
	thread_id int
	at        i64
	active    bool
}

struct ApiTypingEvent {
	event     string
	chat_id   int
	thread_id int
	user_id   int
	user      string
	active    bool
}

struct ChatTyper {
	name    string
	expires i64
}

fn typing_now() i64 {
	return i64(time.sys_mono_now() / u64(time.millisecond))
}

fn parse_typing_event(frame string) ?ApiTypingEvent {
	if !frame.contains('"event":"typing"') {
		return none
	}
	ev := json2.decode[ApiTypingEvent](frame) or { return none }
	if ev.event != 'typing' || ev.chat_id <= 0 || ev.thread_id < 0 || ev.user_id <= 0
		|| (ev.active && ev.user == '') {
		return none
	}
	return ev
}

// Send updates in order so clearing a draft cannot race its last pulse.
fn send_typing_updates(api Api, updates chan TypingUpdate) {
	for {
		update := <-updates or { return }
		if update.active && typing_now() - update.at >= typing_expiry_ms {
			continue
		}
		body := json2.encode({
			'active':    json2.Any(update.active)
			'thread_id': json2.Any(update.thread_id)
		})
		api.request('POST', '/chats/${update.chat_id}/typing', body) or { continue }
	}
}

fn (mut a App) queue_typing(update TypingUpdate) {
	select {
		a.typing_updates <- update {
		}
		else {
		}
	}
}

fn stop_composer_typing(mut a App) {
	previous := a.typing_outgoing
	a.typing_outgoing = TypingUpdate{}
	if previous.active && typing_now() - previous.at < typing_expiry_ms {
		a.queue_typing(TypingUpdate{ ...previous, active: false })
	}
}

fn composer_typing_available(a &App) bool {
	return a.screen == .chat && a.chat.id > 0 && !a.chat.is_saved && !a.thread_browser.open
		&& a.message_actions_target == 0
		&& a.message_edit.message.id == 0
		&& a.message_delete.message.id == 0
		&& thread_can_send(a) && platform_foreground()
}

fn composer_typing_changed(mut a App) {
	if !composer_typing_available(a) || volt_text('composer').trim_space() == '' {
		stop_composer_typing(mut a)
		return
	}
	now := typing_now()
	if a.typing_outgoing.active && now - a.typing_outgoing.at < typing_refresh_ms {
		return
	}
	a.typing_outgoing = TypingUpdate{
		chat_id:   a.chat.id
		thread_id: a.chat.thread_id
		at:        now
		active:    true
	}
	a.queue_typing(a.typing_outgoing)
}

fn apply_typing_event(mut a App, ev ApiTypingEvent) {
	if a.screen != .chat || a.thread_browser.open || a.chat.id != ev.chat_id
		|| a.chat.thread_id != ev.thread_id || a.user_id == ev.user_id {
		return
	}
	if !ev.active {
		a.chat_typers.delete(ev.user_id)
		return
	}
	a.chat_typers[ev.user_id] = ChatTyper{
		name:    if a.chat.contact_user_id == ev.user_id && a.chat.contact_nickname != '' {
			a.chat.contact_nickname
		} else {
			ev.user
		}
		expires: typing_now() + typing_expiry_ms
	}
	schedule_typing_expiry(mut a)
}

fn schedule_typing_expiry(mut a App) {
	if a.typing_timer != 0 || a.chat_typers.len == 0 {
		return
	}
	now := typing_now()
	mut expires := now + typing_expiry_ms
	for _, typer in a.chat_typers {
		if typer.expires < expires {
			expires = typer.expires
		}
	}
	a.typing_timer = volt_after(f64(expires - now) / 1000, fn () {
		mut a := app()
		a.typing_timer = 0
		current := typing_now()
		for id in a.chat_typers.keys() {
			if a.chat_typers[id].expires <= current {
				a.chat_typers.delete(id)
			}
		}
		schedule_typing_expiry(mut a)
		volt_refresh()
	})
}

fn clear_chat_typing(mut a App) {
	a.chat_typers.clear()
	if a.typing_timer != 0 {
		volt_cancel_timer(a.typing_timer)
		a.typing_timer = 0
	}
}

fn typing_label(a &App) string {
	now := typing_now()
	mut name := ''
	for _, typer in a.chat_typers {
		if typer.expires <= now {
			continue
		}
		if name != '' {
			return tr('Several people are typing…')
		}
		name = typer.name
	}
	return if name == '' { '' } else { tr('{name} is typing…').replace('{name}', name) }
}
