// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn test_live_typing_is_scoped_and_expires() {
	ev := parse_typing_event('{"event":"typing","chat_id":42,"thread_id":7,"user_id":3,"user":"alice","active":true}') or {
		assert false
		return
	}
	assert parse_typing_event('{"event":"read","chat_id":42,"user_id":3}') == none
	assert parse_typing_event('{"event":"typing","chat_id":42,"user_id":3,"active":true}') == none
	mut a := App{
		screen:  .chat
		user_id: 1
		chat:    ChatItem{ id: 42, contact_user_id: 3, contact_nickname: 'Al' }
	}
	apply_typing_event(mut a, ev)
	assert typing_label(a) == ''
	a.chat = ChatItem{ ...a.chat, thread_id: 7 }
	apply_typing_event(mut a, ApiTypingEvent{ ...ev, user_id: 1 })
	assert typing_label(a) == ''
	apply_typing_event(mut a, ev)
	assert typing_label(a) == 'Al is typing…'
	apply_typing_event(mut a, ApiTypingEvent{ ...ev, user_id: 4, user: 'bob' })
	assert typing_label(a) == 'Several people are typing…'
	a.chat_typers[4] = ChatTyper{ name: 'bob', expires: typing_now() - 1 }
	assert typing_label(a) == 'Al is typing…'
	apply_typing_event(mut a, ApiTypingEvent{ ...ev, active: false })
	assert typing_label(a) == ''
	clear_chat_typing(mut a)
}
