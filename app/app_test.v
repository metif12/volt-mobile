module main

fn test_parse_live_message_accepts_chat_messages() {
	msg := parse_live_message('{"id":7,"user":"alice","user_id":3,"time":1700000000,"chat_id":42,"text":"enc:v1:{}","is_dm":true,"server_id":0}') or {
		assert false
		return
	}
	assert msg.id == 7
	assert msg.chat_id == 42
	assert msg.user == 'alice'
}

fn test_parse_live_message_skips_other_frames() {
	assert parse_live_message('pong') == none
	assert parse_live_message('{"call_type":"ring","chat_id":42,"from_username":"bob"}') == none
	assert parse_live_message('{"from_user_id":3,"to_user_id":4}') == none
}

fn test_merge_messages_dedupes_and_orders() {
	a := [MsgItem{
		id:   2
		text: 'two'
	}, MsgItem{
		id:   5
		text: 'five'
	}]
	b := [MsgItem{
		id:   1
		text: 'one'
	}, MsgItem{
		id:   5
		text: 'dup'
	}]
	merged := merge_messages(a, b)
	assert merged.map(it.id) == [1, 2, 5]
	assert merged[2].text == 'five'
}
