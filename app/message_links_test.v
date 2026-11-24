module main

import ui2

fn test_message_links_keep_query_and_balanced_punctuation() {
	text := 'Вот (HTTPS://example.com/wiki/A_(B)?q=hello%20world&x=1#top), <https://[::1]/😀> and https://example.org/end.'
	runes := text.runes()
	links := message_links(runes)
	assert links.map(it.url) == [
		'https://example.com/wiki/A_(B)?q=hello%20world&x=1#top',
		'https://[::1]/😀',
		'https://example.org/end',
	]
	assert runes[links[0].start..links[0].end].string().starts_with('HTTPS://')
	assert message_links('http://example.com https:///path https:// javascript:alert(1)'.runes()).len == 0
}

fn test_each_wrapped_part_opens_the_full_message_link() {
	url := 'https://example.com/very/long/path/that/continues/after/wrapping?query=1#end'
	text_style := style(c_text, text_size, false)
	lines := wrap_message_text('See ${url}, please.', text_style, 145, true, {})
	mut fragments := []string{}
	for i, line in lines {
		for element in message_line_elements(line, '42:${i}', ui2.rect(0, i * line_h, 147, line_h),
			text_style) {
			if element.button_behavior {
				assert element.action_id == 'open_message_link:${url}'
				fragments << element.children[0].text
			}
		}
	}
	assert fragments.len > 1
	assert fragments.join('') == url
}

fn test_transcript_links_only_in_confirmed_text_messages() {
	url := 'https://example.com'
	mut a := App{}
	msgs := [MsgItem{ id: 42, text: url }, MsgItem{ client_id: 'pending', text: url, state: .failed }]
	a.transcript_layout.update(msgs, 350, false, a.chat, a.emotes)
	for i, msg in msgs {
		bubble := message_bubble(mut a, msg, a.transcript_layout.rows[i], i.str(), 0, 0, false)
		links := bubble.children.filter(it.accessibility_role == 'link')
		if msg.id > 0 {
			assert links.len == 1
			assert links[0].action_id == 'open_message_link:${url}'
		} else {
			assert links.len == 0
			assert bubble.id == 'resend:pending'
		}
	}
}
