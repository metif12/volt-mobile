// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import ui

fn test_standalone_emote_is_an_accessible_image_in_the_transcript() {
	mut a := App{
		emotes: {
			'hehe': true
		}
	}
	msg := MsgItem{ id: 42, text: ':hehe:' }
	a.transcript_layout.update([msg], 350, false, a.chat, a.emotes)
	row := a.transcript_layout.rows[0]
	assert row.end - row.y == message_meta_h + 2 * bubble_pad_y + standalone_emote_size
	bubble := message_bubble(mut a, msg, row, '42', 0, 0, false)
	images := bubble.children.filter(it.kind == .image)
	assert images.len == 1
	assert images[0].image_path == 'asset:emotes/hehe.webp'
	assert images[0].accessibility_label == ':hehe:'
	assert images[0].frame.height == standalone_emote_size
}

fn test_inline_emotes_wrap_as_images_and_preserve_links_and_literal_shortcodes() {
	catalog := {
		'hehe':  true
		'4head': true
	}
	url := 'https://example.com/:hehe:/path'
	text := 'Привет :hehe::4head: :unknown: `:hehe:` ${url}'
	text_style := style(c_text, text_size, false)
	lines := wrap_message_text(text, text_style, 95, true, catalog)
	mut images := []string{}
	mut labels := []string{}
	mut link_text := []string{}
	mut code := []string{}
	assert lines.len > 1
	for i, line in lines {
		assert line.width <= 95
		for element in message_line_elements(line, i.str(), ui.rect(0, 0, 97, line.height),
			text_style) {
			if element.kind == .image {
				images << element.accessibility_label
				assert element.frame.width == inline_emote_size
			} else if element.button_behavior {
				assert element.action_id == 'open_message_link:${url}'
				link_text << element.children[0].text
			} else if element.children.len > 0 {
				code << element.children[0].text
			} else {
				labels << element.text
			}
		}
	}
	assert images == [':hehe:', ':4head:']
	assert labels.join('').contains(':unknown:')
	assert code.join('') == ':hehe:'
	assert link_text.join('') == url
}
