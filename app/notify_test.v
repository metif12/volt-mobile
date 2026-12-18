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

fn test_recovery_only_replays_unread_messages_from_the_connection_gap() {
	chat := ApiChat{ id: 7, user1_id: 5, last_msg_id: 5, nr_unread: 3 }
	mut page := []ApiMsg{}
	for id in 1 .. 7 {
		page << ApiMsg{ id: id, chat_id: 7, time: 100 + id, user: 'bob' }
	}
	assert missed_notifications(chat, page, 100, 0).map(it.id) == [3, 4, 5]
	assert missed_notifications(chat, page, 104, 0).map(it.id) == [4, 5]
	assert missed_notifications(chat, page, 100, 4).map(it.id) == [5]
	assert missed_notifications(chat, page, 100, 5).len == 0
	assert missed_notifications(chat, page, 100, 0).all(it.is_dm)
}

fn test_recovery_preserves_community_filter_and_deduplicates_live_messages() {
	mut n := new_test_notifier()
	chat := ApiChat{ id: 9, server_id: 2, last_msg_id: 100, nr_unread: 1 }
	raw, item := live(9, 0, false, 9, 'bob', 'hello')
	recovered := missed_notifications(chat, [raw], 0, 0)
	assert recovered.len == 1
	assert recovered[0].server_id == 2
	assert n.observe(recovered[0])
	assert n.notification(recovered[0], item, true) == none
	assert !n.observe(raw)
	assert n.last_observed(9) == 100
	assert n.last_observed(7) == 0
}

fn test_recovery_requests_coalesce_while_worker_is_busy() {
	requests := chan bool{cap: 1}
	request_notification_recovery(requests)
	request_notification_recovery(requests)
	assert requests.len == 1
	assert <-requests
	request_notification_recovery(requests)
	assert requests.len == 1
}

fn test_notification_recovery_survives_restart_without_replaying_old_inbox() {
	assert notification_recovery_start(500, 10000) == 6400
	assert notification_recovery_start(9900, 10000) == 9900
	assert notification_recovery_start(0, 10000) == 6400
	assert notification_recovery_start(11000, 10000) == 6400
	chat := ApiChat{ id: 7, user1_id: 5, last_msg_id: 3, nr_unread: 3 }
	page := [ApiMsg{ chat_id: 7, user: 'bob', id: 1, time: 9800 },
		ApiMsg{ chat_id: 7, user: 'bob', id: 2, time: 9901 },
		ApiMsg{ chat_id: 7, user: 'bob', id: 3, time: 9990 }]
	assert missed_notifications(chat, page, notification_recovery_start(9900, 10000), 0).map(it.id) == [
		2,
		3,
	]
}
