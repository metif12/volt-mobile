// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import ui

fn test_sticker_picker_lists_every_emote_as_a_button() {
	a := App{
		emotes: {
			'pog':   true
			'hehe':  true
			'4head': true
		}
	}
	picker := sticker_picker(a, ui.rect(0, 0, 300, sticker_picker_h))
	buttons := picker.children.filter(it.id.starts_with('sticker:'))
	assert buttons.map(it.id) == ['sticker:4head', 'sticker:hehe', 'sticker:pog']
	assert buttons[0].children[0].image_path == 'asset:emotes/4head.webp'
	assert buttons[1].accessibility_label == 'hehe'
}

fn test_picking_a_sticker_sends_its_shortcode_and_keeps_the_draft() {
	mut a := App{
		screen:      .chat
		chat:        ChatItem{
			id: 42
		}
		emotes:      {
			'hehe': true
		}
		reply_to_id: 7
		// Keep the queued message from going to the network.
		outbox_busy: true
	}
	toggle_sticker_picker(mut a)
	assert a.sticker_picker
	send_sticker(mut a, 'unknown')
	assert a.outbox.len == 0
	send_sticker(mut a, 'hehe')
	assert !a.sticker_picker
	assert a.outbox.len == 1
	assert a.outbox[0].item.text == ':hehe:'
	assert a.outbox[0].item.reply_to_id == 7
	assert a.msgs.map(it.text) == [':hehe:']
}

fn test_sticker_picker_stays_closed_without_emotes() {
	mut a := App{
		screen: .chat
	}
	toggle_sticker_picker(mut a)
	assert !a.sticker_picker
}
