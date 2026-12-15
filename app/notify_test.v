// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn new_test_notifier() &Notifier {
	mut n := &Notifier{}
	n.set_user(5, 'alice')
	n.set_servers([
		ServerItem{
			id:           1
			name:         'friends'
			long_name:    'Friends'
			is_community: false
		},
		ServerItem{
			id:           2
			name:         'vlang'
			is_community: true
		},
	])
	return n
}

fn live(chat_id int, server_id int, is_dm bool, user_id int, user string, text string) (ApiMsg, MsgItem) {
	raw := ApiMsg{
		id:        100
		user:      user
		user_id:   user_id
		time:      1700000000
		chat_id:   chat_id
		text:      text
		is_dm:     is_dm
		server_id: server_id
	}
	return raw, msg_item(raw, text)
}

fn test_direct_message_notifies() {
	mut n := new_test_notifier()
	raw, item := live(7, 0, true, 9, 'bob', 'hi\nthere')
	note := n.notification(raw, item, false) or { panic('no notification') }
	assert note.chat_id == 7
	assert note.sender == 'bob'
	assert note.conversation == ''
	assert note.text == 'hi there'
	assert note.time_ms == 1700000000000
}

fn test_own_messages_do_not_notify() {
	mut n := new_test_notifier()
	raw, item := live(7, 0, true, 5, 'alice', 'from my other device')
	assert n.notification(raw, item, false) == none
}

fn test_deleted_messages_do_not_notify() {
	mut n := new_test_notifier()
	raw, item := live(7, 0, true, 9, 'bob', 'gone')
	assert n.notification(ApiMsg{ ...raw, is_deleted: true }, item, false) == none
}

fn test_group_notifies_community_needs_mention() {
	mut n := new_test_notifier()
	raw, item := live(8, 1, false, 9, 'bob', 'dinner?')
	note := n.notification(raw, item, false) or { panic('no notification') }
	assert note.conversation == 'Friends'
	raw2, item2 := live(9, 2, false, 9, 'bob', 'release is out')
	assert n.notification(raw2, item2, false) == none
	raw3, item3 := live(9, 2, false, 9, 'bob', 'thanks @Alice!')
	note3 := n.notification(raw3, item3, false) or { panic('no mention notification') }
	assert note3.conversation == 'vlang'
	// An unknown server counts as a community until the lists load.
	raw4, item4 := live(10, 3, false, 9, 'bob', 'hello')
	assert n.notification(raw4, item4, false) == none
}

fn test_on_screen_does_not_notify() {
	mut n := new_test_notifier()
	raw, item := live(7, 0, true, 9, 'bob', 'hi')
	n.set_viewing(7)
	assert n.notification(raw, item, true) == none
	assert n.notification(raw, item, false) != none
	n.set_viewing(12)
	assert n.notification(raw, item, true) != none
}

fn test_chat_list_allows_notifications_for_previous_conversation() {
	mut n := new_test_notifier()
	raw, item := live(7, 0, true, 9, 'bob', 'hi')
	mut a := &App{
		screen: .chat
		chat:   ChatItem{
			id: raw.chat_id
		}
	}
	n.set_viewing(viewing_for(a))
	assert n.notification(raw, item, true) == none
	a.screen = .home
	n.set_viewing(viewing_for(a))
	assert n.notification(raw, item, true) != none
}

fn test_signed_out_does_not_notify() {
	mut n := new_test_notifier()
	n.set_user(0, '')
	raw, item := live(7, 0, true, 9, 'bob', 'hi')
	assert n.notification(raw, item, false) == none
}

fn test_mentions() {
	assert mentions('@alice hi', 'alice')
	assert mentions('hey @ALICE.', 'alice')
	assert !mentions('@alicex hi', 'alice')
	assert !mentions('alice', 'alice')
	assert !mentions('@bob @', 'alice')
	assert mentions('@bob @alice', 'alice')
	assert !mentions('@alice', '')
}

fn test_notification_text_is_shortened() {
	long := 'é'.repeat(notification_text_max + 10)
	short := notification_text(long)
	assert short.runes().len == notification_text_max + 1
	assert short.ends_with('…')
}
